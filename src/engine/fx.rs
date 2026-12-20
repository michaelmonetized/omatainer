//! Per-track / per-scene FX chain. Slots are stackable; order is the chain.

use crate::engine::dsp::{Delay, Reverb, Svf};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FxId {
    Comp,
    Spread,
    Balance,
    Reverb,
    Chorus,
    Delay,
    Gate,
    Arp,
    Dist,
    Filter,
    Eq3,
    Eq5,
    Eq8,
}

impl FxId {
    pub fn all() -> &'static [FxId] {
        &[
            FxId::Comp,
            FxId::Spread,
            FxId::Balance,
            FxId::Reverb,
            FxId::Chorus,
            FxId::Delay,
            FxId::Gate,
            FxId::Arp,
            FxId::Dist,
            FxId::Filter,
            FxId::Eq3,
            FxId::Eq5,
            FxId::Eq8,
        ]
    }
    pub fn name(self) -> &'static str {
        match self {
            FxId::Comp => "comp",
            FxId::Spread => "spread",
            FxId::Balance => "balance",
            FxId::Reverb => "reverb",
            FxId::Chorus => "chorus",
            FxId::Delay => "delay",
            FxId::Gate => "gate",
            FxId::Arp => "arp",
            FxId::Dist => "drive",
            FxId::Filter => "filter",
            FxId::Eq3 => "eq3",
            FxId::Eq5 => "eq5",
            FxId::Eq8 => "eq8",
        }
    }
}

#[derive(Clone, Debug)]
pub struct FxSlot {
    pub id: FxId,
    pub on: bool,
    pub mix: f32,
    pub p: [f32; 4],
}

impl FxSlot {
    pub fn new(id: FxId) -> Self {
        let p = match id {
            FxId::Comp => [0.4, 0.35, 0.2, 0.0],
            FxId::Spread => [0.5, 0.0, 0.0, 0.0],
            FxId::Balance => [0.5, 0.0, 0.0, 0.0],
            FxId::Reverb => [0.35, 0.5, 0.0, 0.0],
            FxId::Chorus => [0.4, 0.3, 0.0, 0.0],
            FxId::Delay => [0.4, 0.35, 0.0, 0.0],
            FxId::Gate => [0.15, 0.4, 0.0, 0.0],
            FxId::Arp => [0.25, 0.5, 0.0, 0.0],
            FxId::Dist => [0.25, 0.0, 0.0, 0.0],
            FxId::Filter => [0.5, 0.3, 0.0, 0.0],
            FxId::Eq3 | FxId::Eq5 | FxId::Eq8 => [0.5, 0.5, 0.5, 0.5],
        };
        Self {
            id,
            on: true,
            mix: 0.5,
            p,
        }
    }
}

#[derive(Clone, Debug)]
pub struct FxChain {
    pub slots: Vec<FxSlot>,
    delay: Delay,
    reverb: Reverb,
    chorus: Delay,
    chorus_ph: f32,
    env: f32,
    svf: Svf,
    eq_lp: [crate::engine::dsp::OnePole; 8],
    haas: Delay,
}

impl FxChain {
    fn safe_sr(sr: f32) -> f32 {
        if sr.is_finite() && sr > 1.0 {
            sr.clamp(1_000.0, 384_000.0)
        } else {
            48_000.0
        }
    }

    pub fn new(sr: f32) -> Self {
        let sr = Self::safe_sr(sr);
        let mut chorus = Delay::new((sr * 0.05) as usize);
        chorus.time_samples = sr * 0.012;
        chorus.fb = 0.0;
        chorus.mix = 1.0;
        Self {
            slots: Vec::new(),
            delay: Delay::new((sr * 2.0) as usize),
            reverb: Reverb::new(),
            chorus,
            chorus_ph: 0.0,
            env: 0.0,
            svf: Svf::default(),
            eq_lp: [
                crate::engine::dsp::OnePole::lpf(sr, 80.0),
                crate::engine::dsp::OnePole::lpf(sr, 160.0),
                crate::engine::dsp::OnePole::lpf(sr, 320.0),
                crate::engine::dsp::OnePole::lpf(sr, 640.0),
                crate::engine::dsp::OnePole::lpf(sr, 1280.0),
                crate::engine::dsp::OnePole::lpf(sr, 2560.0),
                crate::engine::dsp::OnePole::lpf(sr, 5120.0),
                crate::engine::dsp::OnePole::lpf(sr, 9000.0),
            ],
            haas: Delay::new((sr * 0.02) as usize),
        }
    }

    pub fn tick(&mut self, x: f32, sr: f32) -> f32 {
        let sr = Self::safe_sr(sr);
        let mut y = if x.is_finite() { x } else { 0.0 };
        if !self.env.is_finite() {
            self.env = 0.0;
        }
        if !self.chorus_ph.is_finite() {
            self.chorus_ph = 0.0;
        }
        let slots = self.slots.clone();
        for s in &slots {
            if !s.on {
                continue;
            }
            let mix = if s.mix.is_finite() {
                s.mix.clamp(0.0, 1.0)
            } else {
                0.0
            };
            let p = [
                if s.p[0].is_finite() {
                    s.p[0].clamp(0.0, 1.0)
                } else {
                    0.5
                },
                if s.p[1].is_finite() {
                    s.p[1].clamp(0.0, 1.0)
                } else {
                    0.5
                },
                if s.p[2].is_finite() {
                    s.p[2].clamp(0.0, 1.0)
                } else {
                    0.5
                },
                if s.p[3].is_finite() {
                    s.p[3].clamp(0.0, 1.0)
                } else {
                    0.5
                },
            ];
            let wet = match s.id {
                FxId::Comp => {
                    self.env = self.env * 0.995 + y.abs() * 0.005;
                    let thr = 0.05 + p[0] * 0.4;
                    let gr = if self.env > thr {
                        thr / self.env.max(1e-6)
                    } else {
                        1.0
                    };
                    y * (1.0 - p[1] + p[1] * gr)
                }
                FxId::Spread | FxId::Balance | FxId::Arp => y,
                FxId::Reverb => {
                    self.reverb.mix = mix;
                    self.reverb.tick(y)
                }
                FxId::Chorus => {
                    self.chorus_ph = (self.chorus_ph + 0.7 / sr).rem_euclid(1.0);
                    self.chorus.time_samples =
                        sr * (0.008 + 0.006 * (self.chorus_ph * std::f32::consts::TAU).sin());
                    self.chorus.mix = mix;
                    self.chorus.tick(y)
                }
                FxId::Delay => {
                    self.delay.fb = p[1].clamp(0.0, 0.95);
                    self.delay.mix = mix;
                    self.delay.tick(y)
                }
                FxId::Gate => {
                    self.env = self.env * 0.98 + y.abs() * 0.02;
                    if self.env < p[0] {
                        y * 0.05
                    } else {
                        y
                    }
                }
                FxId::Dist => (y * (1.0 + p[0] * 8.0)).tanh(),
                FxId::Filter => {
                    let morph = p[0];
                    let cut = 120.0 + p[1] * 8000.0;
                    self.svf.process(y, cut, 0.35, sr, morph)
                }
                FxId::Eq3 => eq_n(&mut self.eq_lp, y, p, 3),
                FxId::Eq5 => eq_n(&mut self.eq_lp, y, p, 5),
                FxId::Eq8 => eq_n(&mut self.eq_lp, y, p, 8),
            };
            let next = y * (1.0 - mix) + wet * mix;
            y = if next.is_finite() { next } else { 0.0 };
        }
        y
    }

    pub fn tick_stereo(&mut self, x: f32, sr: f32) -> (f32, f32) {
        let sr = Self::safe_sr(sr);
        let y = self.tick(x, sr);
        let w = self.width();
        self.haas.time_samples = (w - 0.5).abs() * sr * 0.012;
        self.haas.mix = 1.0;
        self.haas.fb = 0.0;
        let delayed = self.haas.tick(y);
        let (mut l, mut r) = if w >= 0.5 {
            (y, delayed)
        } else {
            let m = (0.5 - w) * 2.0;
            (y * (1.0 - m) + delayed * m, y * (1.0 - m) + delayed * m)
        };
        let bal = self.balance();
        let pan = (bal * 2.0 - 1.0).clamp(-1.0, 1.0);
        l *= (1.0 - pan.max(0.0)).sqrt();
        r *= (1.0 + pan.min(0.0)).sqrt();
        (l, r)
    }

    pub fn width(&self) -> f32 {
        self.slots
            .iter()
            .find(|s| s.id == FxId::Spread && s.on)
            .map(|s| {
                if s.p[0].is_finite() {
                    s.p[0].clamp(0.0, 1.0)
                } else {
                    0.5
                }
            })
            .unwrap_or(0.5)
    }
    pub fn balance(&self) -> f32 {
        self.slots
            .iter()
            .find(|s| s.id == FxId::Balance && s.on)
            .map(|s| {
                if s.p[0].is_finite() {
                    s.p[0].clamp(0.0, 1.0)
                } else {
                    0.5
                }
            })
            .unwrap_or(0.5)
    }
}

fn eq_n(lp: &mut [crate::engine::dsp::OnePole; 8], x: f32, p: [f32; 4], n: usize) -> f32 {
    let n = n.clamp(3, 8);
    let mut prev = 0.0f32;
    let mut acc = 0.0;
    for i in 0..n {
        let c = lp[i.min(7)].tick(x);
        let band = if i + 1 == n { x - prev } else { c - prev };
        prev = c;
        let t = i as f32 / (n - 1) as f32;
        let g = if t < 0.5 {
            p[0] + (p[1] - p[0]) * (t * 2.0)
        } else {
            p[1] + (p[2] - p[1]) * ((t - 0.5) * 2.0)
        };
        acc += band * (0.25 + g * 1.5);
    }
    acc
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fx_chain_stays_finite_across_all_devices_with_nan_params_and_bad_sr() {
        let mut chain = FxChain::new(0.0);
        for &id in FxId::all() {
            let mut slot = FxSlot::new(id);
            slot.mix = f32::NAN;
            slot.p = [f32::NAN, f32::INFINITY, f32::NEG_INFINITY, 2.5];
            chain.slots.push(slot);
        }
        assert!((0.0..=1.0).contains(&chain.width()));
        assert!((0.0..=1.0).contains(&chain.balance()));
        for x in [f32::NAN, f32::INFINITY, 0.75, -0.5] {
            let (l, r) = chain.tick_stereo(x, 0.0);
            assert!(
                l.is_finite() && r.is_finite(),
                "non-finite stereo: {l}, {r}"
            );
        }

        // Valid mix with extreme delay feedback stays bounded and finite
        let mut dchain = FxChain::new(f32::INFINITY);
        let mut dslot = FxSlot::new(FxId::Delay);
        dslot.mix = 1.0;
        dslot.p[1] = 10.0;
        dchain.slots.push(dslot);
        for _ in 0..256 {
            let y = dchain.tick(0.5, 48000.0);
            assert!(y.is_finite());
        }
    }
}
