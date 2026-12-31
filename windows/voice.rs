//! A request-driven, in-memory input for the opted-in RustCraft Suite.
//! The audio callback never touches the filesystem, network or game API.
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use std::collections::VecDeque;
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};

const RATE: u32 = 16_000;
const SAMPLES: usize = 800;
const IDLE: Duration = Duration::from_millis(150);

#[derive(Default)]
struct Capture {
    requested: Option<Instant>,
    running: bool,
    failed: bool,
    samples: VecDeque<i16>,
}

static CAPTURE: LazyLock<Mutex<Capture>> = LazyLock::new(Default::default);

impl Capture {
    fn active(&self) -> bool {
        self.requested.is_some_and(|at| at.elapsed() < IDLE)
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

/// Called only for the suite's reserved input, once per push-to-talk tick.
/// [0] = disabled, [] = buffering, [1, ...] = signed PCM16 LE, [2] = failed.
pub fn frame() -> Vec<u8> {
    if std::env::var("RUSTCRAFT_SUITE_MIC").as_deref() != Ok("1") {
        return vec![0];
    }
    let mut state = CAPTURE.lock().unwrap();
    if !state.active() {
        state.samples.clear();
        state.failed = false;
    }
    state.requested = Some(Instant::now());
    if !state.running && !state.failed {
        state.running = true;
        if std::thread::Builder::new()
            .name("rustcraft-input".into())
            .spawn(record)
            .is_err()
        {
            state.failed = true;
            state.running = false;
        }
    }
    state.read()
}

fn record() {
    let stream = open_stream();
    if stream.is_none() {
        CAPTURE.lock().unwrap().failed = true;
    }
    loop {
        let mut state = CAPTURE.lock().unwrap();
        if state.failed || !state.active() {
            state.samples.clear();
            state.running = false;
            break;
        }
        drop(state);
        std::thread::sleep(Duration::from_millis(20));
    }
    drop(stream);
}

fn open_stream() -> Option<cpal::Stream> {
    let device = cpal::default_host().default_input_device()?;
    let input = device.default_input_config().ok()?;
    let cfg = input.config();
    if cfg.channels == 0 || cfg.sample_rate.0 < RATE {
        return None;
    }
    let stream = match input.sample_format() {
        cpal::SampleFormat::F32 => stream::<f32>(&device, &cfg),
        cpal::SampleFormat::I16 => stream::<i16>(&device, &cfg),
        cpal::SampleFormat::U16 => stream::<u16>(&device, &cfg),
        cpal::SampleFormat::I32 => stream::<i32>(&device, &cfg),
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
            self.phase -= rate;
            if out.len() >= SAMPLES * 2 {
                out.pop_front();
            }
            out.push_back((self.sum / self.count as f32 * 32767.) as i16);
            self.count = 0;
            self.sum = 0.;
        }
    }
}

fn stream<T: cpal::SizedSample + Copy>(
    device: &cpal::Device,
    cfg: &cpal::StreamConfig,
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
                if !state.active() || state.failed {
                    return;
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
            |_| CAPTURE.lock().unwrap().failed = true,
            None,
        )
        .ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bounded_frames() {
        for rate in [16000, 44100, 48000] {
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
