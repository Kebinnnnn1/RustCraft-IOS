//! The launcher grants the Suite access. Only push-to-talk or an explicit local test starts input.
//! Device discovery never records, and neither names nor PCM go to disk.
#[cfg(windows)]
#[path = "voice_windows.rs"]
mod wasapi;
#[cfg(target_os = "ios")]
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
    testing: bool,
    #[cfg(target_os = "ios")]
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
        #[cfg(target_os = "ios")]
        {
            self.last_input = None;
            TALKING.store(false, Ordering::Relaxed);
        }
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
pub fn set_route(name: Option<&str>, duck: bool) {
    DUCK.store(duck, Ordering::Relaxed);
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
    names: Vec<wasapi::Endpoint>,
    scanning: bool,
    scanned: Option<Instant>,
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
                let names = wasapi::devices();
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
            None => list.names.first().map(|e| e.id.clone()),
            Some(old) => list
                .names
                .iter()
                .position(|n| &n.id == old)
                .and_then(|i| list.names.get(i + 1))
                .map(|e| e.id.clone()),
        };
        state.name.clear();
    }
    let label = if state.running && !state.name.is_empty() {
        state.name.clone()
    } else if let Some(n) = &list.selected {
        if let Some(e) = list.names.iter().find(|e| &e.id == n) {
            e.label.clone()
        } else {
            "Disconnected - choose an input".into()
        }
    } else if let Some(n) = list.names.first() {
        format!("Auto: {}", n.label)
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
    if !matches!(action, "frame" | "info" | "next" | "stop" | "test") {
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
    if !matches!(action, "frame" | "test") {
        #[cfg(windows)]
        return Some(input_info(&mut state, action == "next"));
        #[cfg(target_os = "ios")]
        return Some(format!("I:{}", state.name).into_bytes());
    }
    let test = action == "test";
    if !state.active() || test != state.testing {
        state.stop();
        state.testing = test;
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
    let frame = state.read();
    if test && frame.len() > 1 {
        // Return only a local level. Never expose test PCM to a sender.
        let peak = frame[1..]
            .chunks_exact(2)
            .map(|s| i16::from_le_bytes([s[0], s[1]]).unsigned_abs())
            .max()
            .unwrap_or(0);
        return Some(vec![1, (peak / 128).min(255) as u8]);
    }
    Some(frame)
}

#[cfg(windows)]
fn record(generation: u64) {
    let ok = wasapi::record(generation);
    let mut state = CAPTURE.lock().unwrap();
    if state.generation == generation && !ok {
        state.failed = true;
    }
    state.samples.clear();
    state.running = false;
}

#[cfg(target_os = "ios")]
use std::sync::atomic::{AtomicBool, Ordering};
#[cfg(target_os = "ios")]
static TALKING: AtomicBool = AtomicBool::new(false);
#[cfg(target_os = "ios")]
static DUCK: AtomicBool = AtomicBool::new(false);
#[cfg(target_os = "ios")]
pub fn duck_output(data: &mut [f32], channels: usize, rate: u32, gain: &mut f32) {
    let target = if TALKING.load(Ordering::Relaxed) && DUCK.load(Ordering::Relaxed) {
        0.08
    } else {
        1.0
    };
    if target == *gain {
        return;
    }
    let step = 1.0 / (rate.max(1) as f32 * if target < *gain { 0.012 } else { 0.12 });
    for frame in data.chunks_mut(channels.max(1)) {
        *gain += (target - *gain).clamp(-step, step);
        for s in frame {
            *s *= *gain
        }
    }
}

#[cfg(target_os = "ios")]
fn record(generation: u64) {
    TALKING.store(true, Ordering::Relaxed);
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
    TALKING.store(false, Ordering::Relaxed);
    drop(stream);
    let mut state = CAPTURE.lock().unwrap();
    state.samples.clear();
    state.running = false;
}

#[cfg(target_os = "ios")]
fn open_stream(generation: u64) -> Option<cpal::Stream> {
    open_device(&cpal::default_host().default_input_device()?, generation)
}
#[cfg(target_os = "ios")]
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
    // Select a live channel per packet instead of cancelling opposite-phase
    // stereo mics or averaging a single connected input with silent channels.
    #[cfg(any(windows, test))]
    fn packet(
        &mut self,
        bytes: &[u8],
        stride: usize,
        width: usize,
        float: bool,
        rate: u32,
        channel: &mut usize,
        out: &mut VecDeque<i16>,
    ) {
        let decode = |b: &[u8]| -> f32 {
            let value = match (float, b.len()) {
                (true, 4) => f32::from_le_bytes(b.try_into().unwrap()),
                (true, 8) => f64::from_le_bytes(b.try_into().unwrap()) as f32,
                (false, 1) => (b[0] as f32 - 128.) / 128.,
                (false, 2) => i16::from_le_bytes(b.try_into().unwrap()) as f32 / 32768.,
                (false, 3) => i32::from_le_bytes([0, b[0], b[1], b[2]]) as f32 / 2147483648.,
                (false, 4) => i32::from_le_bytes(b.try_into().unwrap()) as f32 / 2147483648.,
                _ => 0.,
            };
            if value.is_finite() {
                value.clamp(-1., 1.)
            } else {
                0.
            }
        };
        if stride > width {
            let mut energy = [0f32; 64];
            for frame in bytes.chunks_exact(stride) {
                for (sum, b) in energy.iter_mut().zip(frame.chunks_exact(width)) {
                    let s = decode(b);
                    *sum += s * s;
                }
            }
            for i in 0..stride / width {
                if energy[i] > energy[*channel] * 4. {
                    *channel = i
                }
            }
        }
        let offset = *channel * width;
        for frame in bytes.chunks_exact(stride) {
            self.push(decode(&frame[offset..offset + width]), rate, out)
        }
    }

    fn push(&mut self, mono: f32, rate: u32, out: &mut VecDeque<i16>) {
        self.sum += mono;
        self.count += 1;
        self.phase += RATE;
        if self.phase >= rate {
            // Narrowband Bluetooth hands-free devices may supply 8 kHz.
            let sample = (self.sum / self.count as f32 * 32767.) as i16;
            while self.phase >= rate {
                self.phase -= rate;
                if out.len() >= SAMPLES * 5 {
                    out.pop_front();
                }
                out.push_back(sample);
            }
            self.count = 0;
            self.sum = 0.;
        }
    }
}

#[cfg(target_os = "ios")]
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
        c.devices.names = ["Webcam", "USB"]
            .map(|n| wasapi::Endpoint {
                id: n.into(),
                label: n.into(),
            })
            .to_vec();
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
    fn active_input_does_not_cancel_out_of_phase_or_silent_channels() {
        for second in [0., -0.5f32] {
            let mut d = Downsample::default();
            let mut out = VecDeque::new();
            let mut channel = 1;
            let data = [0.5f32.to_le_bytes(), second.to_le_bytes()]
                .concat()
                .repeat(2400);
            d.packet(&data, 8, 4, true, 48000, &mut channel, &mut out);
            assert_eq!(out.len(), SAMPLES);
            assert!(out.iter().all(|s| s.unsigned_abs() == 16383));
        }
    }
    #[test]
    fn pcm24_sign_extension_and_nonfinite_float() {
        let mut out = VecDeque::new();
        let mut d = Downsample::default();
        d.packet(&[0, 0, 192], 3, 3, false, 16000, &mut 0, &mut out);
        d.packet(&f32::NAN.to_le_bytes(), 4, 4, true, 16000, &mut 0, &mut out);
        assert_eq!(out, [-16383, 0]);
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
            assert_eq!(c.samples.len(), 5 * SAMPLES);
        }
    }
}
