//! WASAPI shared-mode capture. All COM objects stay on their owning worker.
//! Only enumerate capture endpoints. Never enable loopback on render devices.
use super::{CAPTURE, Downsample, Duration, Instant};
use std::{ptr, thread};
use windows::Win32::{
    Devices::Properties::DEVPKEY_Device_FriendlyName, Media::Audio::*, System::Com::*,
};
use windows::core::{BSTR, Result};

struct Com;
impl Com {
    fn new() -> Result<Self> {
        unsafe {
            CoInitializeEx(None, COINIT_MULTITHREADED).ok()?;
        }
        Ok(Self)
    }
}
impl Drop for Com {
    fn drop(&mut self) {
        unsafe { CoUninitialize() }
    }
}

#[derive(Clone)]
pub(super) struct Endpoint {
    pub id: String,
    pub label: String,
}
fn id(device: &IMMDevice) -> Option<String> {
    unsafe {
        let key = device.GetId().ok()?;
        let value = key.to_string().ok();
        CoTaskMemFree(Some(key.0.cast()));
        value
    }
}
fn label(device: &IMMDevice) -> Option<String> {
    unsafe {
        let store = device.OpenPropertyStore(STGM_READ).ok()?;
        let name = store
            .GetValue(
                (&DEVPKEY_Device_FriendlyName
                    as *const windows::Win32::Devices::Properties::DEVPROPKEY)
                    .cast(),
            )
            .ok()?;
        Some(BSTR::try_from(&name).ok()?.to_string())
    }
}
fn list() -> Result<Vec<(Endpoint, IMMDevice)>> {
    unsafe {
        let host: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
        let default = host
            .GetDefaultAudioEndpoint(eCapture, eConsole)
            .ok()
            .as_ref()
            .and_then(id);
        let inputs = host.EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE)?;
        let mut entries = Vec::new();
        for i in 0..inputs.GetCount()? {
            let Ok(device) = inputs.Item(i) else { continue };
            let Some(id) = id(&device) else { continue };
            let label = label(&device).unwrap_or_else(|| "Windows input".into());
            entries.push((Endpoint { id, label }, device));
        }
        entries.sort_by(|a, b| a.0.id.cmp(&b.0.id));
        let mut counts = std::collections::HashMap::new();
        for (e, _) in &mut entries {
            let count = counts.entry(e.label.clone()).or_insert(0);
            *count += 1;
            if *count > 1 {
                e.label.push_str(&format!(" #{}", *count))
            }
        }
        entries.sort_by_key(|(e, _)| Some(&e.id) != default.as_ref());
        Ok(entries)
    }
}
pub(super) fn devices() -> Vec<Endpoint> {
    let Ok(_com) = Com::new() else { return vec![] };
    list()
        .unwrap_or_default()
        .into_iter()
        .map(|(e, _)| e)
        .collect()
}

struct Format(*mut WAVEFORMATEX);
impl Drop for Format {
    fn drop(&mut self) {
        unsafe { CoTaskMemFree(Some(self.0.cast())) }
    }
}
struct Input {
    client: IAudioClient,
    reader: IAudioCaptureClient,
    rate: u32,
    stride: usize,
    width: usize,
    float: bool,
}
impl Drop for Input {
    fn drop(&mut self) {
        unsafe {
            let _ = self.client.Stop();
        }
    }
}

impl Input {
    fn open(device: &IMMDevice) -> Option<Self> {
        // Reuse the exact endpoint mix format, including its channel mask.
        unsafe {
            let client: IAudioClient = device.Activate(CLSCTX_ALL, None).ok()?;
            let format = Format(client.GetMixFormat().ok()?);
            let f = ptr::read_unaligned(format.0);
            let tag = if f.wFormatTag == 0xfffe && f.cbSize >= 22 {
                let ex = ptr::read_unaligned(format.0.cast::<WAVEFORMATEXTENSIBLE>());
                let guid = ex.SubFormat;
                if guid == windows::Win32::Media::Multimedia::KSDATAFORMAT_SUBTYPE_IEEE_FLOAT {
                    3
                } else if guid == windows::Win32::Media::KernelStreaming::KSDATAFORMAT_SUBTYPE_PCM {
                    1
                } else {
                    return None;
                }
            } else {
                f.wFormatTag
            };
            let width = usize::from(f.wBitsPerSample) / 8;
            let rate = f.nSamplesPerSec;
            let stride = usize::from(f.nBlockAlign);
            if !(8000..=384000).contains(&rate)
                || f.nChannels == 0
                || f.nChannels > 64
                || stride != width * usize::from(f.nChannels)
                || !matches!(
                    (tag, f.wBitsPerSample),
                    (1, 8 | 16 | 24 | 32) | (3, 32 | 64)
                )
            {
                return None;
            }
            client
                .Initialize(AUDCLNT_SHAREMODE_SHARED, 0, 1_000_000, 0, format.0, None)
                .ok()?;
            let reader = client.GetService::<IAudioCaptureClient>().ok()?;
            client.Start().ok()?;
            Some(Self {
                client,
                reader,
                rate,
                stride,
                width,
                float: tag == 3,
            })
        }
    }

    fn poll(&self, generation: u64, down: &mut Downsample, channel: &mut usize) -> Result<bool> {
        unsafe {
            if self.reader.GetNextPacketSize()? == 0 {
                return Ok(false);
            }
            let (mut data, mut frames, mut flags) = (ptr::null_mut(), 0, 0);
            self.reader
                .GetBuffer(&mut data, &mut frames, &mut flags, None, None)?;
            if frames == 0 {
                return Ok(false);
            }
            // Silent WASAPI packets can have a null data pointer.
            let silent = flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32 != 0 || data.is_null();
            let mut state = CAPTURE.lock().unwrap();
            if state.generation == generation && state.active() {
                if silent {
                    for _ in 0..frames {
                        down.push(0., self.rate, &mut state.samples)
                    }
                } else {
                    let bytes = std::slice::from_raw_parts(data, frames as usize * self.stride);
                    down.packet(
                        bytes,
                        self.stride,
                        self.width,
                        self.float,
                        self.rate,
                        channel,
                        &mut state.samples,
                    );
                }
            }
            drop(state);
            self.reader.ReleaseBuffer(frames)?;
            Ok(true)
        }
    }
}

pub(super) fn record(generation: u64) -> bool {
    let Ok(_com) = Com::new() else { return false };
    let selection = CAPTURE.lock().unwrap().devices.selected.clone();
    for (entry, device) in devices_for_capture(selection.as_deref()) {
        {
            let mut state = CAPTURE.lock().unwrap();
            if !state.active() || state.generation != generation {
                return true;
            }
            state.name = entry.label;
        }
        let Some(input) = Input::open(&device) else {
            continue;
        };
        let mut down = Downsample::default();
        let mut channel = 0;
        let mut last = Instant::now();
        loop {
            {
                let state = CAPTURE.lock().unwrap();
                if !state.active() || state.generation != generation {
                    return true;
                }
            }
            match input.poll(generation, &mut down, &mut channel) {
                Ok(true) => last = Instant::now(),
                Ok(false) if last.elapsed() < Duration::from_secs(2) => {
                    thread::sleep(Duration::from_millis(4))
                }
                _ => return false,
            }
        }
    }
    false
}
fn devices_for_capture(selected: Option<&str>) -> impl Iterator<Item = (Endpoint, IMMDevice)> + '_ {
    list()
        .unwrap_or_default()
        .into_iter()
        .filter(move |(e, _)| selected.is_none_or(|s| s == e.id))
}
