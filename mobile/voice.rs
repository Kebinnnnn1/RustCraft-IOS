//! The launcher grants the Suite access. Only mic.frame starts an input.
//! Device discovery never records, and neither names nor PCM go to disk.
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use std::collections::VecDeque;
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};

const RATE: u32 = 16_000;
const SAMPLES: usize = 800;
const IDLE: Duration = Duration::from_millis(250);

#[derive(Default)]
struct Capture {
    requested: Option<Instant>,
    generation: u64,
    running: bool,
    failed: bool,
    last_input: Option<Instant>,
    samples: VecDeque<i16>,
    name: String,
    #[cfg(target_os = "ios")]
    allowed: bool,
    #[cfg(windows)]
    devices: Devices,
}

static CAPTURE: LazyLock<Mutex<Capture>> = LazyLock::new(Default::default);

impl Capture {
    fn active(&self) -> bool {
        self.requested.is_some_and(|at| at.elapsed() < IDLE)
    }

    fn stop(&mut self) {
        self.generation = self.generation.wrapping_add(1);
        self.requested = None;
        self.last_input = None;
        self.samples.clear();
        self.failed = false;
    }

    fn read(&mut self) -> Vec<u8> {
        if self.failed {
            return vec![2];
        }
        if self.samples.len() < SAMPLES {
            return Vec::new();
        }
        let mut frame = Vec::with_capacity(1 + 2 * SAMPLES);
        frame.push(1);
        for sample in self.samples.drain(..SAMPLES) {
            frame.extend_from_slice(&sample.to_le_bytes());
        }
        frame
    }
}

// AVAudioSession owns route selection. Invalidate the stream immediately on
// revocation, interruption or a new route, even if an old callback is pending.
#[cfg(target_os = "ios")]
pub fn set_route(name: Option<&str>) {
    let mut state = CAPTURE.lock().unwrap();
    if state.allowed != name.is_some() || state.name != name.unwrap_or_default() {
        state.stop();
        state.allowed = name.is_some();
        state.name = name.unwrap_or_default().to_owned();
    }
}

#[cfg(windows)]
#[derive(Default)]
struct Devices {
    selected: Option<String>,
    names: Vec<String>,
    scanning: bool,
    scanned: Option<Instant>,
}

#[cfg(windows)]
fn devices() -> Vec<(String, cpal::Device)> {
    let host = cpal::default_host();
    let mut result = Vec::new();
    for device in host
        .default_input_device()
        .into_iter()
        .chain(host.input_devices().into_iter().flatten())
    {
        let name = device.name().unwrap_or_else(|_| "Windows input".into());
        if !result.iter().any(|(n, _)| *n == name) {
            result.push((name, device));
        }
    }
    result
}

#[cfg(windows)]
fn input_info(state: &mut Capture, next: bool) -> Vec<u8> {
    let list = &mut state.devices;
    if !state.running
        && !list.scanning
        && list
            .scanned
            .is_none_or(|at| at.elapsed() >= Duration::from_secs(2))
    {
        list.scanning = true;
        if std::thread::Builder::new()
            .name("rustcraft-input-list".into())
            .spawn(|| {
                let names = devices().into_iter().map(|(n, _)| n).collect();
                let mut state = CAPTURE.lock().unwrap();
                state.devices.names = names;
                state.devices.scanned = Some(Instant::now());
                state.devices.scanning = false;
            })
            .is_err()
        {
            list.scanning = false;
        }
    }
    if next && !state.running && !list.names.is_empty() {
        list.selected = match &list.selected {
            None => list.names.first().cloned(),
            Some(old) => list
                .names
                .iter()
                .position(|n| n == old)
                .and_then(|i| list.names.get(i + 1))
                .cloned(),
        };
        state.name.clear();
    }
    let label = if state.running && !state.name.is_empty() {
        state.name.clone()
    } else if let Some(n) = &list.selected {
        if list.names.contains(n) {
            n.clone()
        } else {
            format!("Disconnected: {n}")
        }
    } else if let Some(n) = list.names.first() {
        format!("Auto: {n}")
    } else if list.scanning {
        "Detecting inputs...".into()
    } else {
        "No input detected".into()
    };
    format!("W:{label}").into_bytes()
}

/// Suite-only config service. Retain the original PCM response format.
/// [0] = disabled, [] = buffering, [1, ...] = signed PCM16 LE, [2] = failed.
pub fn request(path: &str) -> Option<Vec<u8>> {
    let action = path.strip_prefix("rustcraft_suite/mic.")?;
    if !matches!(action, "frame" | "info" | "next" | "stop") {
        return None;
    }
    let mut state = CAPTURE.lock().unwrap();
    #[cfg(windows)]
    let allowed = std::env::var("RUSTCRAFT_SUITE_MIC").as_deref() == Ok("1");
    #[cfg(target_os = "ios")]
    let allowed = state.allowed;
    if !allowed {
        return Some(vec![0]);
    }
    if action == "stop" {
        state.stop();
        return Some(vec![]);
    }
    if action != "frame" {
        #[cfg(windows)]
        return Some(input_info(&mut state, action == "next"));
        #[cfg(target_os = "ios")]
        return Some(format!("I:{}", state.name).into_bytes());
    }
    if !state.active() {
        state.stop()
    }
    state.requested = Some(Instant::now());
    if !state.running && !state.failed {
        state.running = true;
        #[cfg(windows)]
        state.name.clear();
        let generation = state.generation;
        if std::thread::Builder::new()
            .name("rustcraft-input".into())
            .spawn(move || record(generation))
            .is_err()
        {
            state.failed = true;
            state.running = false;
        }
    }
    Some(state.read())
}

fn record(generation: u64) {
    let stream = open_stream(generation);
    let started = Instant::now();
    loop {
        let mut state = CAPTURE.lock().unwrap();
        if state.generation != generation || !state.active() {
            break;
        }
        if stream.is_none()
            || state.failed
            || state.last_input.unwrap_or(started).elapsed() > Duration::from_secs(2)
        {
            state.failed = true;
            break;
        }
        drop(state);
        std::thread::sleep(Duration::from_millis(20));
    }
    drop(stream);
    let mut state = CAPTURE.lock().unwrap();
    state.samples.clear();
    state.running = false;
}

fn open_stream(generation: u64) -> Option<cpal::Stream> {
    #[cfg(windows)]
    {
        let selected = CAPTURE.lock().unwrap().devices.selected.clone();
        for (name, device) in devices() {
            if selected.as_ref().is_some_and(|n| *n != name) {
                continue;
            }
            {
                let mut state = CAPTURE.lock().unwrap();
                if !state.active() || state.generation != generation {
                    return None;
                }
                state.name = name;
            }
            if let Some(stream) = open_device(&device, generation) {
                return Some(stream);
            }
        }
        None
    }
    #[cfg(target_os = "ios")]
    {
        open_device(&cpal::default_host().default_input_device()?, generation)
    }
}

fn open_device(device: &cpal::Device, generation: u64) -> Option<cpal::Stream> {
    let input = device.default_input_config().ok()?;
    let cfg = input.config();
    if cfg.channels == 0 || cfg.sample_rate.0 == 0 {
        return None;
    }
    let stream = match input.sample_format() {
        cpal::SampleFormat::F32 => stream::<f32>(device, &cfg, generation),
        cpal::SampleFormat::F64 => stream::<f64>(device, &cfg, generation),
        cpal::SampleFormat::I8 => stream::<i8>(device, &cfg, generation),
        cpal::SampleFormat::I16 => stream::<i16>(device, &cfg, generation),
        cpal::SampleFormat::I24 => stream::<cpal::I24>(device, &cfg, generation),
        cpal::SampleFormat::I32 => stream::<i32>(device, &cfg, generation),
        cpal::SampleFormat::I64 => stream::<i64>(device, &cfg, generation),
        cpal::SampleFormat::U8 => stream::<u8>(device, &cfg, generation),
        cpal::SampleFormat::U16 => stream::<u16>(device, &cfg, generation),
        cpal::SampleFormat::U32 => stream::<u32>(device, &cfg, generation),
        cpal::SampleFormat::U64 => stream::<u64>(device, &cfg, generation),
        _ => None,
    }?;
    stream.play().ok()?;
    Some(stream)
}

#[derive(Default)]
struct Downsample {
    phase: u32,
    sum: f32,
    count: u32,
}

impl Downsample {
    fn push(&mut self, mono: f32, rate: u32, out: &mut VecDeque<i16>) {
        self.sum += mono;
        self.count += 1;
        self.phase += RATE;
        if self.phase >= rate {
            // Narrowband Bluetooth hands-free devices may supply 8 kHz.
            let sample = (self.sum / self.count as f32 * 32767.) as i16;
            while self.phase >= rate {
                self.phase -= rate;
                if out.len() >= SAMPLES * 2 {
                    out.pop_front();
                }
                out.push_back(sample);
            }
            self.count = 0;
            self.sum = 0.;
        }
    }
}

fn stream<T: cpal::SizedSample + Copy>(
    device: &cpal::Device,
    cfg: &cpal::StreamConfig,
    generation: u64,
) -> Option<cpal::Stream>
where
    f32: cpal::FromSample<T>,
{
    let channels = usize::from(cfg.channels);
    let rate = cfg.sample_rate.0;
    let mut down = Downsample::default();
    device
        .build_input_stream(
            cfg,
            move |data: &[T], _| {
                let mut state = CAPTURE.lock().unwrap();
                if state.generation != generation || !state.active() || state.failed {
                    return;
                }
                if !data.is_empty() {
                    state.last_input = Some(Instant::now())
                }
                for frame in data.chunks_exact(channels) {
                    let mono = frame
                        .iter()
                        .map(|&s| cpal::Sample::to_sample::<f32>(s))
                        .sum::<f32>()
                        / channels as f32;
                    down.push(mono, rate, &mut state.samples);
                }
            },
            move |_| {
                let mut state = CAPTURE.lock().unwrap();
                if state.generation == generation {
                    state.failed = true
                }
            },
            None,
        )
        .ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stopping_discards_queued_audio_and_invalidates_callbacks() {
        let mut c = Capture {
            requested: Some(Instant::now()),
            ..Capture::default()
        };
        let old = c.generation;
        c.samples.resize(SAMPLES, 123);
        c.stop();
        assert_ne!(old, c.generation);
        assert!(!c.active());
        assert!(c.read().is_empty());
    }

    #[cfg(windows)]
    #[test]
    fn choosing_an_input_never_opens_it() {
        let mut c = Capture::default();
        c.devices.scanned = Some(Instant::now());
        c.devices.names = vec!["Webcam".into(), "USB".into()];
        for (next, label) in [
            (false, "W:Auto: Webcam"),
            (true, "W:Webcam"),
            (true, "W:USB"),
            (true, "W:Auto: Webcam"),
        ] {
            assert_eq!(input_info(&mut c, next), label.as_bytes());
            assert!(!c.running && !c.active());
        }
    }

    #[test]
    fn bounded_frames() {
        for rate in [8000, 16000, 32000, 44100, 48000, 96000] {
            let mut c = Capture::default();
            let mut d = Downsample::default();
            for _ in 0..rate / 20 {
                d.push(0.5, rate, &mut c.samples);
            }
            let frame = c.read();
            assert_eq!(frame.len(), 1601);
            assert_eq!(&frame[..3], &[1, 255, 63]);
            assert!(c.read().is_empty());
            for _ in 0..rate {
                d.push(1., rate, &mut c.samples);
            }
            assert_eq!(c.samples.len(), 2 * SAMPLES);
        }
    }
}
