//! Real-time-safe DSP primitives used by the mixer, decks, and instruments.

#[inline]
fn finite_or(x: f32, fallback: f32) -> f32 {
    if x.is_finite() {
        x
    } else {
        fallback
    }
}

#[inline]
fn safe_sr(sr: f32) -> f32 {
    if sr.is_finite() && sr > 1.0 {
        sr.clamp(1_000.0, 384_000.0)
    } else {
        48_000.0
    }
}

#[derive(Clone, Copy, Debug)]
pub struct OnePole {
    pub a: f32,
    pub z: f32,
}

impl OnePole {
    pub fn lpf(sr: f32, hz: f32) -> Self {
        let sr = safe_sr(sr);
        let hz = finite_or(hz, 1000.0).clamp(0.0, sr * 0.49);
        let a = (-2.0 * std::f32::consts::PI * hz / sr).exp();
        Self { a, z: 0.0 }
    }
    pub fn tick(&mut self, x: f32) -> f32 {
        let x = finite_or(x, 0.0);
        if !self.z.is_finite() {
            self.z = 0.0;
        }
        let a = finite_or(self.a, 0.0).clamp(0.0, 1.0);
        self.z = x + a * (self.z - x);
        self.z
    }
}

/// State-variable filter. `morph` 0 = LP, 0.5 = BP-ish, 1 = HP (Serato channel filter).
#[derive(Clone, Copy, Debug, Default)]
pub struct Svf {
    pub ic1eq: f32,
    pub ic2eq: f32,
}

impl Svf {
    pub fn process(&mut self, x: f32, cutoff: f32, res: f32, sr: f32, morph: f32) -> f32 {
        let x = finite_or(x, 0.0);
        let sr = safe_sr(sr);
        let cutoff = finite_or(cutoff, 1000.0).max(1.0);
        let res = finite_or(res, 0.0).clamp(0.0, 0.95);
        let morph = finite_or(morph, 0.0).clamp(0.0, 1.0);
        if !self.ic1eq.is_finite() || !self.ic2eq.is_finite() {
            self.ic1eq = 0.0;
            self.ic2eq = 0.0;
        }
        let f = (std::f32::consts::PI * cutoff / sr)
            .clamp(0.0001, 0.45)
            .tan();
        let g = f;
        let k = 2.0 - res * 1.8;
        let a1 = 1.0 / (1.0 + g * (g + k));
        let a2 = g * a1;
        let a3 = g * a2;
        let v3 = x - self.ic2eq;
        let v1 = a1 * self.ic1eq + a2 * v3;
        let v2 = self.ic2eq + a2 * self.ic1eq + a3 * v3;
        self.ic1eq = 2.0 * v1 - self.ic1eq;
        self.ic2eq = 2.0 * v2 - self.ic2eq;
        let lp = v2;
        let hp = x - k * v1 - lp;
        let bp = v1;
        if morph < 0.5 {
            let t = morph * 2.0;
            lp * (1.0 - t) + bp * t
        } else {
            let t = (morph - 0.5) * 2.0;
            bp * (1.0 - t) + hp * t
        }
    }
}

#[derive(Clone, Copy, Debug)]
pub struct ThreeBand {
    pub low: OnePole,
    pub high: OnePole,
    pub low_g: f32,
    pub mid_g: f32,
    pub high_g: f32,
}

impl ThreeBand {
    pub fn new(sr: f32) -> Self {
        Self {
            low: OnePole::lpf(sr, 250.0),
            high: OnePole::lpf(sr, 3200.0),
            low_g: 1.0,
            mid_g: 1.0,
            high_g: 1.0,
        }
    }
    pub fn tick(&mut self, x: f32) -> f32 {
        let x = finite_or(x, 0.0);
        let l = self.low.tick(x);
        let h_lp = self.high.tick(x);
        let h = x - h_lp;
        let m = h_lp - l;
        let lg = finite_or(self.low_g, 0.0);
        let mg = finite_or(self.mid_g, 0.0);
        let hg = finite_or(self.high_g, 0.0);
        l * lg + m * mg + h * hg
    }
}

#[derive(Clone, Debug)]
pub struct Delay {
    buf: Vec<f32>,
    w: usize,
    pub time_samples: f32,
    pub fb: f32,
    pub mix: f32,
}

impl Delay {
    pub fn new(max: usize) -> Self {
        Self {
            buf: vec![0.0; max.max(64)],
            w: 0,
            time_samples: 12000.0,
            fb: 0.35,
            mix: 0.0,
        }
    }
    pub fn tick(&mut self, x: f32) -> f32 {
        let x = finite_or(x, 0.0);
        let len = self.buf.len();
        if len < 4 {
            return x;
        }
        let n = len as f32;
        let t = finite_or(self.time_samples, 1.0).clamp(1.0, n - 2.0);
        let fb = finite_or(self.fb, 0.0).clamp(-0.98, 0.98);
        let mix = finite_or(self.mix, 0.0).clamp(0.0, 1.0);
        let w = self.w % len;
        let r = (w as f32 - t + n).rem_euclid(n);
        let i = (r as usize) % len;
        let f = r.fract().clamp(0.0, 1.0);
        let a = finite_or(self.buf[i], 0.0);
        let b = finite_or(self.buf[(i + 1) % len], 0.0);
        let y = a + (b - a) * f;
        self.buf[w] = finite_or(x + y * fb, 0.0);
        self.w = (w + 1) % len;
        x * (1.0 - mix) + y * mix
    }
}

#[derive(Clone, Debug)]
pub struct Reverb {
    delays: [Delay; 4],
    pub mix: f32,
}

impl Reverb {
    pub fn new() -> Self {
        let mut d = [
            Delay::new(3011),
            Delay::new(4057),
            Delay::new(5059),
            Delay::new(2333),
        ];
        d[0].time_samples = 1307.0;
        d[1].time_samples = 1637.0;
        d[2].time_samples = 1999.0;
        d[3].time_samples = 887.0;
        for x in &mut d {
            x.fb = 0.72;
            x.mix = 1.0;
        }
        Self {
            delays: d,
            mix: 0.0,
        }
    }
    pub fn tick(&mut self, x: f32) -> f32 {
        let x = finite_or(x, 0.0);
        let mix = finite_or(self.mix, 0.0).clamp(0.0, 1.0);
        let mut y = 0.0;
        for (i, d) in self.delays.iter_mut().enumerate() {
            let s = if i % 2 == 0 { x } else { -x };
            y += d.tick(s);
        }
        x * (1.0 - mix) + (y * 0.25) * mix
    }
}

#[derive(Clone, Copy, Debug, Default)]
pub struct Env {
    pub level: f32,
    pub stage: u8, // 0 idle 1 att 2 dec 3 sus 4 rel
    pub att: f32,
    pub dec: f32,
    pub sus: f32,
    pub rel: f32,
}

impl Env {
    pub fn adsr(sr: f32, a: f32, d: f32, s: f32, r: f32) -> Self {
        let sr = safe_sr(sr);
        let rate_for = |sec: f32| -> f32 {
            let sec = finite_or(sec, 0.01).clamp(0.0, 60.0);
            1.0 / (sec * sr).max(1.0)
        };
        Self {
            level: 0.0,
            stage: 0,
            att: rate_for(a),
            dec: rate_for(d),
            sus: finite_or(s, 0.5).clamp(0.0, 1.0),
            rel: rate_for(r),
        }
    }
    pub fn on(&mut self) {
        self.stage = 1;
    }
    pub fn off(&mut self) {
        self.stage = 4;
    }
    pub fn tick(&mut self) -> f32 {
        if !self.level.is_finite() {
            self.level = 0.0;
        }
        let att = if self.att.is_finite() && self.att > 0.0 {
            self.att
        } else {
            1.0
        };
        let dec = if self.dec.is_finite() && self.dec > 0.0 {
            self.dec
        } else {
            1.0
        };
        let rel = if self.rel.is_finite() && self.rel > 0.0 {
            self.rel
        } else {
            1.0
        };
        let sus = finite_or(self.sus, 0.0).clamp(0.0, 1.0);
        match self.stage {
            1 => {
                self.level += att;
                if self.level >= 1.0 {
                    self.level = 1.0;
                    self.stage = 2;
                }
            }
            2 => {
                self.level -= dec * (1.0 - sus);
                if self.level <= sus {
                    self.level = sus;
                    self.stage = 3;
                }
            }
            3 => {
                self.level = self.level.clamp(0.0, 1.0);
            }
            4 => {
                self.level -= rel;
                if self.level <= 0.0 {
                    self.level = 0.0;
                    self.stage = 0;
                }
            }
            _ => self.level = 0.0,
        }
        self.level.clamp(0.0, 1.0)
    }
    pub fn active(&self) -> bool {
        self.stage != 0
    }
}

#[derive(Clone, Copy, Debug)]
pub struct Voice {
    pub note: u8,
    pub vel: f32,
    pub phase: f32,
    pub phase2: f32,
    pub env: Env,
    #[allow(dead_code)]
    pub cutoff: f32,
    pub kind: u8, // 0 analog bass, 1 keys, 2 pad
}

impl Voice {
    pub fn new(sr: f32, kind: u8) -> Self {
        let env = match kind {
            0 => Env::adsr(sr, 0.005, 0.18, 0.35, 0.12),
            1 => Env::adsr(sr, 0.008, 0.22, 0.45, 0.28),
            _ => Env::adsr(sr, 0.04, 0.4, 0.7, 0.8),
        };
        Self {
            note: 0,
            vel: 0.0,
            phase: 0.0,
            phase2: 0.0,
            env,
            cutoff: 1200.0,
            kind,
        }
    }
    pub fn trig(&mut self, note: u8, vel: f32) {
        self.note = note.min(127);
        self.vel = finite_or(vel, 0.0).clamp(0.0, 1.0);
        self.env.on();
    }
    pub fn tick(&mut self, sr: f32, cutoff: f32, res_svf: &mut Svf) -> f32 {
        if !self.env.active() || !sr.is_finite() || sr <= 0.0 {
            return 0.0;
        }
        let note = self.note.min(127);
        let hz = 440.0 * 2f32.powf((note as f32 - 69.0) / 12.0);
        let inc = hz / sr;
        if !inc.is_finite() {
            return 0.0;
        }
        if !self.phase.is_finite() {
            self.phase = 0.0;
        }
        if !self.phase2.is_finite() {
            self.phase2 = 0.0;
        }
        self.phase = (self.phase + inc).rem_euclid(1.0);
        self.phase2 = (self.phase2 + inc * 0.997).rem_euclid(1.0);
        let saw = self.phase * 2.0 - 1.0;
        let sq = if self.phase < 0.5 { 0.7 } else { -0.7 };
        let sine = (self.phase * std::f32::consts::TAU).sin();
        let osc = match self.kind {
            0 => saw * 0.7 + sq * 0.3,
            1 => saw * 0.35 + sine * 0.65,
            _ => sine * 0.6 + (self.phase2 * 2.0 - 1.0) * 0.4,
        };
        let e = self.env.tick();
        let max_cf = (sr * 0.42).max(80.0);
        let cf = finite_or(cutoff + e * 1800.0, 1000.0).clamp(80.0, max_cf);
        let y = res_svf.process(osc * e * finite_or(self.vel, 0.0), cf, 0.35, sr, 0.0);
        y * 0.35
    }
}

#[derive(Clone, Debug)]
pub struct Poly {
    pub voices: Vec<Voice>,
    pub filters: Vec<Svf>,
    #[allow(dead_code)]
    pub kind: u8,
    pub cutoff: f32,
}

impl Poly {
    pub fn new(sr: f32, kind: u8, n: usize) -> Self {
        Self {
            voices: (0..n).map(|_| Voice::new(sr, kind)).collect(),
            filters: vec![Svf::default(); n],
            kind,
            cutoff: if kind == 0 { 700.0 } else { 1800.0 },
        }
    }
    pub fn note_on(&mut self, note: u8, vel: f32) {
        if self.voices.is_empty() {
            return;
        }
        let note = note.min(127);
        if let Some(v) = self
            .voices
            .iter_mut()
            .find(|v| !v.env.active() || v.note == note)
        {
            v.trig(note, vel);
            return;
        }
        let i = self
            .voices
            .iter()
            .enumerate()
            .min_by(|a, b| a.1.env.level.total_cmp(&b.1.env.level))
            .map(|(i, _)| i)
            .unwrap_or(0);
        self.voices[i].trig(note, vel);
    }
    pub fn note_off(&mut self, note: u8) {
        let note = note.min(127);
        for v in &mut self.voices {
            if v.note == note && v.env.stage != 0 && v.env.stage != 4 {
                v.env.off();
            }
        }
    }
    pub fn tick(&mut self, sr: f32) -> f32 {
        let mut s = 0.0;
        let cut = self.cutoff;
        for (v, f) in self.voices.iter_mut().zip(self.filters.iter_mut()) {
            s += v.tick(sr, cut, f);
        }
        s
    }
}

#[derive(Clone, Debug)]
pub struct Sample {
    pub name: String,
    pub sr: u32,
    pub ch: u16,
    pub data: Vec<f32>,
    pub peaks: std::sync::Arc<Vec<[f32; 3]>>,
    pub bpm: f32,
    #[allow(dead_code)]
    pub path: String,
}

impl Sample {
    pub fn frames(&self) -> usize {
        if self.ch == 0 {
            0
        } else {
            self.data.len() / self.ch as usize
        }
    }
    pub fn at(&self, pos: f64) -> (f32, f32) {
        if self.data.is_empty() || self.ch == 0 || !pos.is_finite() {
            return (0.0, 0.0);
        }
        let frames = self.frames();
        if frames < 2 || pos < 0.0 || pos >= (frames - 1) as f64 {
            return (0.0, 0.0);
        }
        let i = pos.floor() as usize;
        if i + 1 >= frames {
            return (0.0, 0.0);
        }
        let f = (pos - i as f64) as f32;
        let ch = self.ch as usize;
        if ch >= 2 {
            let l0 = finite_or(self.data[i * ch], 0.0);
            let r0 = finite_or(self.data[i * ch + 1], 0.0);
            let l1 = finite_or(self.data[(i + 1) * ch], 0.0);
            let r1 = finite_or(self.data[(i + 1) * ch + 1], 0.0);
            (l0 + (l1 - l0) * f, r0 + (r1 - r0) * f)
        } else {
            let a = finite_or(self.data[i], 0.0);
            let b = finite_or(self.data[i + 1], 0.0);
            let y = a + (b - a) * f;
            (y, y)
        }
    }
}

#[allow(dead_code)]
pub fn db(g: f32) -> f32 {
    if !g.is_finite() || g <= 0.0001 {
        0.0
    } else {
        10f32.powf(g / 20.0)
    }
}

pub fn xfader_gains(x: f32, curve: f32) -> (f32, f32) {
    // x 0 = full A, 1 = full B. curve 0 = linear, 1 = fast cut (Serato).
    let x = finite_or(x, 0.5).clamp(0.0, 1.0);
    let curve = finite_or(curve, 0.35).clamp(0.0, 1.0);
    let pow = 1.0 + curve * 2.5;
    let a = (1.0 - x).powf(pow);
    let b = x.powf(pow);
    (a, b)
}

#[allow(dead_code)]
pub fn cubic(p: f32) -> f32 {
    p * p * (3.0 - 2.0 * p)
}

pub fn limiter(x: f32) -> f32 {
    if x.is_finite() {
        x.tanh()
    } else {
        0.0
    }
}

#[allow(dead_code)]
pub fn midi_to_hz(n: u8) -> f32 {
    440.0 * 2f32.powf((n.min(127) as f32 - 69.0) / 12.0)
}

pub fn resample_mono(src: &[f32], ratio: f32) -> Vec<f32> {
    if src.is_empty() {
        return Vec::new();
    }
    let ratio = finite_or(ratio, 1.0).clamp(0.25, 4.0);
    let n = ((src.len() as f32) / ratio).max(1.0) as usize;
    let mut o = vec![0.0f32; n];
    for (i, s) in o.iter_mut().enumerate() {
        let x = i as f32 * ratio;
        let j = x as usize;
        let f = x.fract();
        let a = finite_or(src[j.min(src.len() - 1)], 0.0);
        let b = finite_or(src[(j + 1).min(src.len() - 1)], 0.0);
        *s = a + (b - a) * f;
    }
    o
}

/// Render a one-shot drum hit into a mono buffer at `sr`.
pub fn synth_drum(kind: u8, sr: u32) -> Vec<f32> {
    if sr == 0 {
        return Vec::new();
    }
    let sr = sr.min(384_000);
    let n = (sr as f32 * 0.55) as usize;
    let mut o = vec![0.0; n];
    match kind {
        0 => {
            // kick
            let mut ph = 0.0;
            for (i, s) in o.iter_mut().enumerate() {
                let t = i as f32 / sr as f32;
                let env = (-t * 8.5).exp();
                let hz = 148.0 * (-t * 18.0).exp() + 38.0;
                ph += hz / sr as f32;
                let click = if t < 0.003 {
                    (1.0 - t / 0.003) * 0.4
                } else {
                    0.0
                };
                *s = (ph * std::f32::consts::TAU).sin() * env + click;
            }
        }
        1 => {
            // snare
            let mut seed = 1u32;
            let mut ph = 0.0;
            for (i, s) in o.iter_mut().enumerate() {
                seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                let nse = (seed as f32 / u32::MAX as f32) * 2.0 - 1.0;
                let t = i as f32 / sr as f32;
                let env = (-t * 14.0).exp();
                ph += 190.0 / sr as f32;
                *s = (ph * std::f32::consts::TAU).sin() * env * 0.35 + nse * env * 0.7;
            }
        }
        2 => {
            // closed hat
            let mut seed = 7u32;
            let mut lp = 0.0;
            for (i, s) in o.iter_mut().enumerate() {
                seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                let nse = (seed as f32 / u32::MAX as f32) * 2.0 - 1.0;
                let t = i as f32 / sr as f32;
                let env = (-t * 55.0).exp();
                lp = lp + 0.35 * (nse - lp);
                *s = (nse - lp) * env * 0.55;
            }
            o.truncate((sr as f32 * 0.09) as usize);
        }
        3 => {
            // clap
            let mut seed = 3u32;
            for (i, s) in o.iter_mut().enumerate() {
                seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                let nse = (seed as f32 / u32::MAX as f32) * 2.0 - 1.0;
                let t = i as f32 / sr as f32;
                let burst = [0.0, 0.012, 0.024, 0.04];
                let mut e: f32 = 0.0;
                for b in burst {
                    if t >= b {
                        e = e.max((-((t - b) * 70.0)).exp());
                    }
                }
                *s = nse * e * 0.7;
            }
            o.truncate((sr as f32 * 0.25) as usize);
        }
        4 => {
            // open hat
            let mut seed = 11u32;
            let mut lp = 0.0;
            for (i, s) in o.iter_mut().enumerate() {
                seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                let nse = (seed as f32 / u32::MAX as f32) * 2.0 - 1.0;
                let t = i as f32 / sr as f32;
                let env = (-t * 8.0).exp();
                lp = lp + 0.25 * (nse - lp);
                *s = (nse - lp) * env * 0.4;
            }
        }
        _ => {
            // tom
            let mut ph = 0.0;
            for (i, s) in o.iter_mut().enumerate() {
                let t = i as f32 / sr as f32;
                let env = (-t * 9.0).exp();
                let hz = 220.0 * (-t * 6.0).exp() + 80.0;
                ph += hz / sr as f32;
                *s = (ph * std::f32::consts::TAU).sin() * env * 0.8;
            }
        }
    }
    // fade tail
    let fade = (sr as f32 * 0.01) as usize;
    let n = o.len();
    for i in 0..fade.min(n) {
        let g = i as f32 / fade as f32;
        o[n - 1 - i] *= g;
    }
    o
}

pub fn peaks_3band(data: &[f32], ch: u16, buckets: usize) -> Vec<[f32; 3]> {
    if data.is_empty() || ch == 0 {
        return vec![[0.0; 3]; buckets.max(1)];
    }
    let frames = data.len() / ch as usize;
    let buckets = buckets.max(1);
    let mut out = vec![[0.0f32; 3]; buckets];
    let mut lp = 0.0f32;
    let mut bp = 0.0f32;
    for (b, slot) in out.iter_mut().enumerate() {
        let a = b * frames / buckets;
        let z = ((b + 1) * frames / buckets).min(frames);
        let mut l = 0.0;
        let mut m = 0.0;
        let mut h = 0.0;
        let mut c = 0.0;
        for i in a..z {
            let raw = if ch >= 2 {
                0.5 * (data[i * ch as usize] + data[i * ch as usize + 1])
            } else {
                data[i]
            };
            let s = finite_or(raw, 0.0);
            lp += 0.08 * (s - lp);
            bp += 0.22 * (s - lp - bp);
            let hi = s - lp - bp;
            l += lp.abs();
            m += bp.abs();
            h += hi.abs();
            c += 1.0;
        }
        if c > 0.0 {
            *slot = [(l / c).min(1.0), (m / c).min(1.0), (h / c).min(1.0)];
        }
    }
    out
}

pub fn detect_bpm(data: &[f32], ch: u16, sr: u32) -> f32 {
    if data.is_empty() || ch == 0 || sr == 0 {
        return 120.0;
    }
    let hop = 512usize;
    let frames = data.len() / ch as usize;
    let mut env = Vec::with_capacity(frames / hop + 1);
    for i in (0..frames).step_by(hop) {
        let mut e = 0.0;
        let end = (i + hop).min(frames);
        for k in i..end {
            let raw = if ch >= 2 {
                0.5 * (data[k * ch as usize] + data[k * ch as usize + 1])
            } else {
                data[k]
            };
            let s = finite_or(raw, 0.0);
            e += s * s;
        }
        env.push((e / hop as f32).sqrt());
    }
    if env.len() < 8 {
        return 120.0;
    }
    let mut flux = vec![0.0; env.len()];
    for i in 1..env.len() {
        flux[i] = (env[i] - env[i - 1]).max(0.0);
    }
    let hop_t = hop as f32 / sr as f32;
    let mut best_bpm = 120.0;
    let mut best = 0.0f32;
    let mut bpm = 70.0f32;
    while bpm <= 180.0 {
        let period = 60.0 / bpm / hop_t;
        if !period.is_finite() || period < 2.0 {
            bpm += 0.5;
            continue;
        }
        let mut acc = 0.0;
        let mut n = 0.0;
        let mut t = period;
        while t < flux.len() as f32 - 1.0 {
            let i = t as usize;
            if let Some(&v) = flux.get(i) {
                acc += v;
                n += 1.0;
            }
            t += period;
        }
        if n > 0.0 {
            let score = acc / n;
            if score > best {
                best = score;
                best_bpm = bpm;
            }
        }
        bpm += 0.5;
    }
    if best_bpm < 85.0 {
        best_bpm *= 2.0;
    }
    if best_bpm > 170.0 {
        best_bpm *= 0.5;
    }
    best_bpm
}

pub fn decode_audio(path: &std::path::Path) -> anyhow::Result<Sample> {
    use std::fs::File;
    use symphonia::core::audio::SampleBuffer;
    use symphonia::core::codecs::DecoderOptions;
    use symphonia::core::formats::FormatOptions;
    use symphonia::core::io::MediaSourceStream;
    use symphonia::core::meta::MetadataOptions;
    use symphonia::core::probe::Hint;

    let file = File::open(path)?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let probed = symphonia::default::get_probe().format(
        &hint,
        mss,
        &FormatOptions::default(),
        &MetadataOptions::default(),
    )?;
    let mut format = probed.format;
    let track = format
        .default_track()
        .ok_or_else(|| anyhow::anyhow!("no audio track"))?;
    let id = track.id;
    let mut decoder =
        symphonia::default::get_codecs().make(&track.codec_params, &DecoderOptions::default())?;
    let sr = track.codec_params.sample_rate.unwrap_or(48000);
    let mut ch = track.codec_params.channels.map(|c| c.count()).unwrap_or(2) as u16;
    let mut data = Vec::new();
    let mut spec = None;
    loop {
        let pkt = match format.next_packet() {
            Ok(p) => p,
            Err(symphonia::core::errors::Error::IoError(e))
                if e.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break;
            }
            Err(symphonia::core::errors::Error::ResetRequired) => break,
            Err(_) => break,
        };
        if pkt.track_id() != id {
            continue;
        }
        match decoder.decode(&pkt) {
            Ok(buf) => {
                if spec.is_none() {
                    spec = Some(*buf.spec());
                    ch = buf.spec().channels.count() as u16;
                }
                let mut sb = SampleBuffer::<f32>::new(buf.capacity() as u64, *buf.spec());
                sb.copy_interleaved_ref(buf);
                data.extend_from_slice(sb.samples());
            }
            Err(_) => continue,
        }
    }
    if data.is_empty() {
        anyhow::bail!("empty decode");
    }
    let peaks = std::sync::Arc::new(peaks_3band(&data, ch, 2048));
    let bpm = detect_bpm(&data, ch, sr);
    Ok(Sample {
        name: path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("track")
            .to_string(),
        sr,
        ch,
        data,
        peaks,
        bpm,
        path: path.to_string_lossy().into(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filters_and_delay_stay_finite_on_nan_inf_and_bad_sr() {
        let mut lp = OnePole::lpf(0.0, f32::NAN);
        assert!(lp.tick(f32::NAN).is_finite());
        assert!(lp.tick(f32::INFINITY).is_finite());
        assert!(lp.tick(0.5).is_finite());

        let mut svf = Svf::default();
        for &(x, cut, res, sr, morph) in &[
            (f32::NAN, 1000.0, 0.5, 48000.0, 0.5),
            (1.0, f32::INFINITY, f32::NAN, 0.0, 9.0),
            (f32::NEG_INFINITY, -50.0, 5.0, -44100.0, -3.0),
            (0.25, 800.0, 0.4, 48000.0, 0.5),
        ] {
            let y = svf.process(x, cut, res, sr, morph);
            assert!(y.is_finite(), "svf non-finite output: {y}");
        }

        let mut tb = ThreeBand::new(0.0);
        tb.low_g = f32::NAN;
        tb.mid_g = f32::INFINITY;
        assert!(tb.tick(f32::NAN).is_finite());
        assert!(tb.tick(0.5).is_finite());

        let mut delay = Delay::new(16);
        delay.time_samples = f32::NAN;
        delay.fb = f32::INFINITY;
        delay.mix = f32::NAN;
        for _ in 0..128 {
            assert!(delay.tick(f32::NAN).is_finite());
            assert!(delay.tick(0.5).is_finite());
        }

        let mut rev = Reverb::new();
        rev.mix = f32::NAN;
        assert!(rev.tick(f32::INFINITY).is_finite());
        assert!(rev.tick(0.25).is_finite());
    }

    #[test]
    fn env_voice_and_poly_handle_empty_nan_low_sr_and_high_notes() {
        let mut env = Env::adsr(0.0, f32::INFINITY, f32::NAN, f32::NAN, f32::INFINITY);
        env.on();
        for _ in 0..10 {
            let v = env.tick();
            assert!(v.is_finite() && (0.0..=1.0).contains(&v));
        }
        env.off();
        for _ in 0..10 {
            assert!(env.tick().is_finite());
        }

        // Empty Poly must not panic
        let mut empty = Poly::new(48000.0, 0, 0);
        empty.note_on(60, 0.8);
        empty.note_off(60);
        assert_eq!(empty.tick(48000.0), 0.0);

        // Poly with NaN voice level must not panic on voice stealing, and note > 127 releases cleanly
        let mut poly = Poly::new(48000.0, 1, 2);
        poly.note_on(200, f32::NAN);
        poly.note_on(201, 0.8);
        poly.voices[0].env.level = f32::NAN;
        poly.note_on(202, 0.9);
        // Low sample rate (sr <= 190) and zero/NaN sr must not panic on clamp(80.0, sr * 0.42)
        assert!(poly.tick(100.0).is_finite());
        assert_eq!(poly.tick(0.0), 0.0);
        assert_eq!(poly.tick(f32::NAN), 0.0);
        poly.note_off(202);
        assert!(
            poly.voices.iter().all(|v| v.note <= 127),
            "all voice notes must clamp to MIDI 0..=127"
        );
        assert!(
            poly.voices
                .iter()
                .filter(|v| v.note == 127)
                .all(|v| v.env.stage == 0 || v.env.stage == 4),
            "note_off(>127) must release normalized note 127"
        );
    }

    #[test]
    fn sample_at_and_helpers_handle_nan_zero_channels_and_extreme_sr() {
        let bad_ch = Sample {
            name: "bad".into(),
            sr: 0,
            ch: 0,
            data: vec![0.5, 0.25],
            peaks: std::sync::Arc::new(Vec::new()),
            bpm: 120.0,
            path: String::new(),
        };
        assert_eq!(bad_ch.at(f64::NAN), (0.0, 0.0));
        assert_eq!(bad_ch.at(0.0), (0.0, 0.0));

        let nan_data = Sample {
            name: "nan".into(),
            sr: 48000,
            ch: 2,
            data: vec![f32::NAN, f32::INFINITY, 0.5, -0.5],
            peaks: std::sync::Arc::new(Vec::new()),
            bpm: 120.0,
            path: String::new(),
        };
        let (l, r) = nan_data.at(0.5);
        assert!(l.is_finite() && r.is_finite());
        assert_eq!(nan_data.at(f64::NAN), (0.0, 0.0));
        assert_eq!(nan_data.at(-1.0), (0.0, 0.0));
        assert_eq!(nan_data.at(1.0), (0.0, 0.0));

        let (ga, gb) = xfader_gains(f32::NAN, f32::NEG_INFINITY);
        assert!(ga.is_finite() && gb.is_finite());
        assert_eq!(limiter(f32::NAN), 0.0);
        assert_eq!(limiter(f32::INFINITY), 0.0);
        assert!(resample_mono(&[0.5, f32::NAN, -0.5], f32::NAN)
            .iter()
            .all(|v| v.is_finite()));
        assert!(synth_drum(0, 0).is_empty());
        assert!(!synth_drum(0, u32::MAX).is_empty());
        assert!(peaks_3band(&[f32::NAN, 0.5, f32::INFINITY, -0.5], 2, 4)
            .iter()
            .flatten()
            .all(|v| v.is_finite()));
        assert_eq!(detect_bpm(&[0.5; 4096], 1, 0), 120.0);
        assert!(detect_bpm(&[f32::NAN; 8192], 1, 48000).is_finite());
    }
}
