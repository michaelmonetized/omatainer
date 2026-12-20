use crate::engine::RtEngine;
use anyhow::Context;
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use parking_lot::Mutex;
use std::cell::RefCell;
use std::sync::Arc;

pub struct AudioOut {
    pub sr: u32,
    pub _stream: cpal::Stream,
}

fn select_output_config(device: &cpal::Device) -> anyhow::Result<cpal::SupportedStreamConfig> {
    if let Ok(cfg) = device.default_output_config() {
        return Ok(cfg);
    }
    let mut best: Option<cpal::SupportedStreamConfig> = None;
    let ranges = device.supported_output_configs().context(
        "no supported audio output configurations (check PipeWire/ALSA with wpctl status)",
    )?;
    for range in ranges {
        let preferred_sr = cpal::SampleRate(48_000);
        let candidate =
            if range.min_sample_rate() <= preferred_sr && preferred_sr <= range.max_sample_rate() {
                range.with_sample_rate(preferred_sr)
            } else {
                range.with_max_sample_rate()
            };
        let better = match &best {
            None => true,
            Some(cur) => {
                let c_stereo = candidate.channels() >= 2;
                let b_stereo = cur.channels() >= 2;
                let c_f32 = matches!(candidate.sample_format(), cpal::SampleFormat::F32);
                let b_f32 = matches!(cur.sample_format(), cpal::SampleFormat::F32);
                (c_stereo, c_f32) > (b_stereo, b_f32)
            }
        };
        if better {
            best = Some(candidate);
        }
    }
    best.context("no usable audio output configuration found (check PipeWire/ALSA)")
}

pub fn start(rt: Arc<Mutex<RtEngine>>) -> anyhow::Result<AudioOut> {
    let host = cpal::default_host();
    let device = host.default_output_device().context(
        "no default audio output device (check PipeWire/ALSA with wpctl status or pactl info)",
    )?;
    let cfg = select_output_config(&device)?;
    if cfg.channels() == 0 {
        anyhow::bail!("audio output configuration reported 0 channels");
    }
    let sr = cfg.sample_rate().0;
    if sr == 0 {
        anyhow::bail!("audio output configuration reported 0 Hz sample rate");
    }
    let err_fn = |e| eprintln!("warning: omatainer audio stream error: {e}");
    let stream = match cfg.sample_format() {
        cpal::SampleFormat::F32 => build::<f32>(&device, &cfg.into(), rt.clone(), err_fn)?,
        cpal::SampleFormat::F64 => build::<f64>(&device, &cfg.into(), rt.clone(), err_fn)?,
        cpal::SampleFormat::I16 => build::<i16>(&device, &cfg.into(), rt.clone(), err_fn)?,
        cpal::SampleFormat::U16 => build::<u16>(&device, &cfg.into(), rt.clone(), err_fn)?,
        cpal::SampleFormat::I32 => build::<i32>(&device, &cfg.into(), rt.clone(), err_fn)?,
        cpal::SampleFormat::U32 => build::<u32>(&device, &cfg.into(), rt.clone(), err_fn)?,
        cpal::SampleFormat::I8 => build::<i8>(&device, &cfg.into(), rt.clone(), err_fn)?,
        cpal::SampleFormat::U8 => build::<u8>(&device, &cfg.into(), rt.clone(), err_fn)?,
        other => anyhow::bail!("unsupported audio sample format {other}"),
    };
    let (prev_sr, applied_sr) = {
        let mut e = rt.lock();
        let prev = e.sr.round().max(1.0) as u32;
        e.set_sample_rate(sr);
        let applied = e.sr.round().max(1.0) as u32;
        (prev, applied)
    };
    if let Err(err) = stream.play().context("failed to start audio output stream") {
        rt.lock().set_sample_rate(prev_sr);
        return Err(err);
    }
    Ok(AudioOut {
        sr: applied_sr,
        _stream: stream,
    })
}

fn build<T>(
    device: &cpal::Device,
    cfg: &cpal::StreamConfig,
    rt: Arc<Mutex<RtEngine>>,
    err_fn: impl Fn(cpal::StreamError) + Send + 'static,
) -> anyhow::Result<cpal::Stream>
where
    T: cpal::SizedSample + cpal::FromSample<f32>,
{
    let ch = cfg.channels as usize;
    thread_local! {
        static BUF: RefCell<Vec<f32>> = const { RefCell::new(Vec::new()) };
    }
    let stream = device.build_output_stream(
        cfg,
        move |data: &mut [T], _| {
            BUF.with(|buf| {
                let mut buf = buf.borrow_mut();
                if buf.len() < data.len() {
                    buf.resize(data.len(), 0.0);
                }
                let slice = &mut buf[..data.len()];
                slice.fill(0.0);
                if let Some(mut e) = rt.try_lock() {
                    e.process_interleaved(slice, ch);
                }
                for (i, s) in slice.iter().enumerate() {
                    data[i] = T::from_sample(*s);
                }
            });
        },
        err_fn,
        None,
    )?;
    Ok(stream)
}
