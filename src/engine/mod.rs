pub mod audio;
pub mod dsp;
pub mod fx;
pub mod midi;

use crate::engine::dsp::{
    detect_bpm, limiter, peaks_3band, resample_mono, synth_drum, xfader_gains, Delay, Poly, Reverb,
    Sample, Svf, ThreeBand,
};
use parking_lot::Mutex;
use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

pub const TRACKS: usize = 8;
pub const SCENES: usize = 8;
pub const DECKS: usize = 2;
pub const HOTCUES: usize = 8;

#[inline]
fn finite_or(x: f32, fallback: f32) -> f32 {
    if x.is_finite() {
        x
    } else {
        fallback
    }
}

#[inline]
fn safe_sr_f32(sr: f32) -> f32 {
    if sr.is_finite() && sr > 0.0 {
        sr.clamp(8_000.0, 384_000.0)
    } else {
        48_000.0
    }
}

#[inline]
fn safe_bpm(bpm: f32) -> f32 {
    if bpm.is_finite() && bpm > 1.0 {
        bpm.clamp(40.0, 240.0)
    } else {
        120.0
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum View {
    Session,
    Arrange,
    Compose,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum ClipKind {
    Empty,
    Midi,
    Audio,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct MidiNote {
    pub pitch: u8,
    pub start: f32,
    pub len: f32,
    pub vel: u8,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Clip {
    pub kind: ClipKind,
    pub name: String,
    pub bars: f32,
    pub notes: Vec<MidiNote>,
    pub gain: f32,
    #[serde(skip)]
    #[allow(dead_code)]
    pub audio: Option<Arc<Sample>>,
}

impl Clip {
    pub fn empty() -> Self {
        Self {
            kind: ClipKind::Empty,
            name: String::new(),
            bars: 1.0,
            notes: Vec::new(),
            gain: 1.0,
            audio: None,
        }
    }
    pub fn occupied(&self) -> bool {
        self.kind != ClipKind::Empty
    }
}

#[derive(Clone, Copy, Debug)]
pub struct PlayingClip {
    pub scene: u8,
    pub start_beat: f64,
    pub last_beat: f64,
    pub looping: bool,
}

#[derive(Clone, Debug)]
pub struct TrackRt {
    pub name: String,
    pub clips: [Clip; SCENES],
    pub playing: Option<PlayingClip>,
    pub gain: f32,
    pub pan: f32,
    pub mute: bool,
    pub solo: bool,
    pub armed: bool,
    pub kind: u8, // 0 drums 1 bass 2 keys 3 pad 4 audio
    pub poly: Poly,
    pub eq: ThreeBand,
    pub meter: f32,
    pub drum_samples: [Arc<Sample>; 6],
    pub drum_pos: [Option<(usize, f64)>; 16],
    pub fx: fx::FxChain,
    pub arp_note: Option<u8>,
}

#[derive(Clone, Debug)]
pub struct HotCue {
    pub set: bool,
    pub pos: f64,
}

#[derive(Clone, Debug)]
pub struct DeckRt {
    pub audio: Option<Arc<Sample>>,
    pub pos: f64,
    pub rate: f32,
    pub target_rate: f32,
    pub pitch: f32, // -1..1 mapped around 1.0
    pub playing: bool,
    pub cue_pos: f64,
    pub touching: bool,
    pub vinyl: bool,
    pub keylock: bool,
    pub sync: bool,
    pub gain: f32,
    pub eq: ThreeBand,
    pub filter: Svf,
    #[allow(dead_code)]
    pub filter_morph: f32, // 0.5 = bypass-ish, 0 LP 1 HP. 0.5 + offset
    pub filter_amt: f32, // 0.5 = noon
    pub pfl: bool,
    pub hotcues: [HotCue; HOTCUES],
    pub loop_on: bool,
    pub loop_start: f64,
    pub loop_len: f64,
    pub bpm: f32,
    pub meter: f32,
    pub title: String,
    pub scratch: f32,
    pub eq_cut: [bool; 4],
    pub eq_solo: i8,
    pub eq_store: [f32; 4],
    pub pitch_range: u8,
    pub sync_bpm: f32,
    pub grain_i: f32,
    pub grain_origin: f64,
    pub prev_origin: f64,
}

impl DeckRt {
    fn new(sr: f32) -> Self {
        Self {
            audio: None,
            pos: 0.0,
            rate: 1.0,
            target_rate: 1.0,
            pitch: 0.5,
            playing: false,
            cue_pos: 0.0,
            touching: false,
            vinyl: true,
            keylock: false,
            sync: false,
            gain: 0.85,
            eq: ThreeBand::new(sr),
            filter: Svf::default(),
            filter_morph: 0.5,
            filter_amt: 0.5,
            pfl: false,
            hotcues: std::array::from_fn(|_| HotCue {
                set: false,
                pos: 0.0,
            }),
            loop_on: false,
            loop_start: 0.0,
            loop_len: 0.0,
            bpm: 124.0,
            meter: 0.0,
            title: String::new(),
            scratch: 0.0,
            eq_cut: [false; 4],
            eq_solo: -1,
            eq_store: [1.0, 1.0, 1.0, 0.85],
            pitch_range: 0,
            sync_bpm: 124.0,
            grain_i: 0.0,
            grain_origin: 0.0,
            prev_origin: 0.0,
        }
    }

    fn pitch_rate(&self) -> f32 {
        let span = match self.pitch_range {
            1 => 0.16,
            2 => 0.50,
            _ => 0.08,
        };
        1.0 + (self.pitch - 0.5) * 2.0 * span
    }

    fn play_rate(&self) -> f32 {
        if self.playing || self.touching {
            self.pitch_rate()
        } else {
            0.0
        }
    }
}

#[derive(Clone, Copy, Debug)]
pub enum FxKind {
    Echo,
    Reverb,
    Filter,
}

pub struct RtEngine {
    pub sr: f32,
    pub playing: bool,
    pub recording: bool,
    pub bpm: f32,
    pub beat: f64,
    pub quant: f32,
    pub view: View,
    pub xfader: f32,
    pub xfader_curve: f32,
    pub master: f32,
    pub cue_mix: f32,
    pub tracks: Vec<TrackRt>,
    pub decks: [DeckRt; DECKS],
    pub delay: Delay,
    pub reverb: Reverb,
    pub fx_kind: [FxKind; 3],
    pub fx_wet: [f32; 3],
    pub tap: Vec<Instant>,
    pub selected_track: usize,
    pub selected_scene: usize,
    pub selected_deck: usize,
    pub library_sel: usize,
    pub cmd_rx: crossbeam_channel::Receiver<Command>,
    pub snap: Arc<Mutex<Snapshot>>,
    #[allow(dead_code)]
    clock_accum: f64,
    cpu_acc: f32,
    frames_done: u64,
    metronome: bool,
    metro_phase: u8,
    scratch: Vec<f32>,
    pub quantize: bool,
    pub sampler_bank: usize,
    pub sampler_inst: i8,
    pub sampler_oct: i8,
    pub sampler_poly: Poly,
    pub sampler_banks: Vec<String>,
    pub pad_banks: Vec<[Arc<Sample>; 16]>,
    pub pad_voices: [Option<(Arc<Sample>, f64, f32)>; 16],
    pub builtin: [Option<Arc<Sample>>; 2],
    pub fx_view: i16,
    pub scene_fx: fx::FxChain,
    pub compose_armed: bool,
}

#[derive(Clone, Debug, Default, Serialize)]
pub struct DeckSnap {
    pub title: String,
    pub playing: bool,
    pub pos: f64,
    pub frames: f64,
    pub bpm: f32,
    pub pitch: f32,
    pub gain: f32,
    pub eq: [f32; 3],
    pub filter: f32,
    pub vinyl: bool,
    pub sync: bool,
    pub keylock: bool,
    pub pfl: bool,
    pub loop_on: bool,
    pub hotcues: [bool; HOTCUES],
    pub meter: f32,
    #[serde(skip)]
    pub peaks: std::sync::Arc<Vec<[f32; 3]>>,
    pub duration: f32,
    pub eq_cut: [bool; 4],
    pub eq_solo: i8,
    pub pitch_range: u8,
}

#[derive(Clone, Debug, Serialize)]
pub struct TrackSnap {
    pub name: String,
    pub gain: f32,
    pub pan: f32,
    pub mute: bool,
    pub solo: bool,
    pub armed: bool,
    pub meter: f32,
    pub playing_scene: i8,
    pub clip_progress: f32,
    pub clip_looping: bool,
    pub clips: Vec<ClipSnap>,
}

#[derive(Clone, Debug, Serialize)]
pub struct ClipSnap {
    pub kind: u8,
    pub name: String,
    pub bars: f32,
}

#[derive(Clone, Debug, Serialize)]
pub struct Snapshot {
    pub playing: bool,
    pub recording: bool,
    pub bpm: f32,
    pub beat: f64,
    pub bar: u32,
    pub beat_in_bar: f32,
    pub master: f32,
    pub xfader: f32,
    pub cue_mix: f32,
    pub view: u8,
    pub selected_track: usize,
    pub selected_scene: usize,
    pub selected_deck: usize,
    pub tracks: Vec<TrackSnap>,
    pub decks: Vec<DeckSnap>,
    pub midi: Vec<String>,
    pub cpu: f32,
    pub fx_wet: [f32; 3],
    pub metronome: bool,
    pub quant: f32,
    pub quantize: bool,
    pub sampler_bank: usize,
    pub sampler_inst: i8,
    pub sampler_oct: i8,
    pub sampler_banks: Vec<String>,
    pub fx_view: i16,
    pub fx_slots: Vec<(String, bool, f32, [f32; 4])>,
}

impl Default for Snapshot {
    fn default() -> Self {
        Self {
            playing: false,
            recording: false,
            bpm: 124.0,
            beat: 0.0,
            bar: 1,
            beat_in_bar: 0.0,
            master: 0.85,
            xfader: 0.5,
            cue_mix: 0.0,
            view: 0,
            selected_track: 0,
            selected_scene: 0,
            selected_deck: 0,
            tracks: Vec::new(),
            decks: Vec::new(),
            midi: Vec::new(),
            cpu: 0.0,
            fx_wet: [0.0; 3],
            metronome: false,
            quant: 1.0,
            quantize: true,
            sampler_bank: 0,
            sampler_inst: -1,
            sampler_oct: 3,
            sampler_banks: vec!["Kit".into()],
            fx_view: -1,
            fx_slots: Vec::new(),
        }
    }
}

#[derive(Clone, Debug)]
#[allow(dead_code)]
pub enum Command {
    Play,
    Stop,
    TogglePlay,
    Record,
    Tap(Instant),
    SetBpm(f32),
    LaunchClip {
        track: u8,
        scene: u8,
    },
    LaunchScene {
        scene: u8,
    },
    StopTrack {
        track: u8,
    },
    DeckPlay {
        deck: u8,
    },
    DeckCue {
        deck: u8,
    },
    DeckSync {
        deck: u8,
    },
    DeckJog {
        deck: u8,
        delta: f32,
    },
    DeckTouch {
        deck: u8,
        on: bool,
    },
    DeckPitch {
        deck: u8,
        value: f32,
    },
    DeckGain {
        deck: u8,
        value: f32,
    },
    DeckEq {
        deck: u8,
        band: u8,
        value: f32,
    },
    DeckFilter {
        deck: u8,
        value: f32,
    },
    DeckPfl {
        deck: u8,
    },
    DeckHotCue {
        deck: u8,
        pad: u8,
        del: bool,
    },
    DeckLoop {
        deck: u8,
        beats: f32,
    },
    DeckLoopIn {
        deck: u8,
    },
    DeckLoopOut {
        deck: u8,
    },
    DeckLoadSelected {
        deck: u8,
    },
    DeckVinyl {
        deck: u8,
    },
    DeckKeylock {
        deck: u8,
    },
    DeckAudio {
        deck: u8,
        audio: Arc<Sample>,
    },
    DeckSeek {
        deck: u8,
        frac: f32,
    },
    DeckUnload {
        deck: u8,
    },
    LoadBuiltin {
        deck: u8,
        stem: u8,
    },
    Xfader(f32),
    Master(f32),
    CueMix(f32),
    TrackGain {
        track: u8,
        value: f32,
    },
    TrackPan {
        track: u8,
        value: f32,
    },
    Mute {
        track: u8,
    },
    Solo {
        track: u8,
    },
    Arm {
        track: u8,
    },
    Browse(f32),
    Select {
        track: usize,
        scene: usize,
    },
    SelectDeck(usize),
    SetView(View),
    LiveNoteOn {
        ch: u8,
        note: u8,
        vel: u8,
    },
    LiveNoteOff {
        ch: u8,
        note: u8,
    },
    SetNotes {
        track: u8,
        scene: u8,
        notes: Vec<MidiNote>,
    },
    FxWet {
        slot: u8,
        value: f32,
    },
    FxSelect {
        slot: u8,
    },
    Quant(f32),
    Metronome,
    LearnCapture {
        param: String,
        ch: u8,
        d1: u8,
        d2: u8,
        status: u8,
    },
    NudgeBpm(f32),
    ToggleQuant,
    DeckLoopDouble {
        deck: u8,
    },
    DeckLoopHalf {
        deck: u8,
    },
    DeckReloop {
        deck: u8,
    },
    DeckMatch,
    DeckEqCut {
        deck: u8,
        band: u8,
    },
    DeckEqSolo {
        deck: u8,
        band: u8,
    },
    DeckPitchRange {
        deck: u8,
    },
    FireClip {
        track: u8,
        scene: u8,
        looping: bool,
    },
    ToggleScene {
        scene: u8,
    },
    RestartScene {
        scene: u8,
    },
    AddScene {
        scene: u8,
    },
    SamplerPad {
        pad: u8,
        on: bool,
    },
    SamplerBank(usize),
    SamplerInst(i8),
    SamplerOct(i8),
    OpenFxTrack(u8),
    OpenFxScene(u8),
    CloseFx,
    FxAdd(u8),
    FxToggle(usize),
    FxMix {
        slot: usize,
        value: f32,
    },
    FxParam {
        slot: usize,
        p: u8,
        value: f32,
    },
}

impl RtEngine {
    pub fn new(
        sr: f32,
        cmd_rx: crossbeam_channel::Receiver<Command>,
        snap: Arc<Mutex<Snapshot>>,
    ) -> Self {
        let sr = safe_sr_f32(sr);
        let drums = build_kit(sr as u32);
        let names = [
            "Drums", "Bass", "Keys", "Pad", "Perc", "Vocal", "FX", "Spare",
        ];
        let kinds = [0u8, 1, 2, 3, 0, 4, 3, 1];
        let tracks = (0..TRACKS)
            .map(|i| TrackRt {
                name: names[i].into(),
                clips: std::array::from_fn(|_| Clip::empty()),
                playing: None,
                gain: 0.8,
                pan: 0.0,
                mute: false,
                solo: false,
                armed: false,
                kind: kinds[i],
                poly: Poly::new(sr, kinds[i].min(2), 8),
                eq: ThreeBand::new(sr),
                meter: 0.0,
                drum_samples: drums.clone(),
                drum_pos: [None; 16],
                fx: fx::FxChain::new(sr),
                arp_note: None,
            })
            .collect();
        let mut e = Self {
            sr,
            playing: false,
            recording: false,
            bpm: 124.0,
            beat: 0.0,
            quant: 1.0,
            view: View::Session,
            xfader: 0.5,
            xfader_curve: 0.35,
            master: 0.85,
            cue_mix: 0.0,
            tracks,
            decks: [DeckRt::new(sr), DeckRt::new(sr)],
            delay: Delay::new((sr * 2.0) as usize),
            reverb: Reverb::new(),
            fx_kind: [FxKind::Echo, FxKind::Reverb, FxKind::Filter],
            fx_wet: [0.0, 0.0, 0.0],
            tap: Vec::new(),
            selected_track: 0,
            selected_scene: 0,
            selected_deck: 0,
            library_sel: 0,
            cmd_rx,
            snap,
            clock_accum: 0.0,
            cpu_acc: 0.0,
            frames_done: 0,
            metronome: false,
            metro_phase: 0,
            scratch: Vec::new(),
            quantize: true,
            sampler_bank: 0,
            sampler_inst: -1,
            sampler_oct: 3,
            sampler_poly: Poly::new(sr, 1, 8),
            sampler_banks: vec!["Kit".into(), "Perc".into(), "Hits".into()],
            pad_banks: build_pad_banks(sr as u32),
            pad_voices: std::array::from_fn(|_| None),
            builtin: [None, None],
            fx_view: -1,
            scene_fx: fx::FxChain::new(sr),
            compose_armed: false,
        };
        e.seed_demo();
        let (stem_a, stem_b) = demo_stems(sr as u32, e.bpm);
        e.builtin = [Some(stem_a.clone()), Some(stem_b.clone())];
        e.apply(Command::DeckAudio {
            deck: 0,
            audio: stem_a,
        });
        e.apply(Command::DeckAudio {
            deck: 1,
            audio: stem_b,
        });
        e.publish();
        e
    }

    pub fn set_sample_rate(&mut self, sr: u32) {
        if sr == 0 {
            return;
        }
        let sr = sr.clamp(8_000, 384_000);
        if (sr as f32 - self.sr).abs() < 1.0 {
            return;
        }
        self.sr = sr as f32;
        self.delay = Delay::new((sr as f32 * 2.0) as usize);
        let drums = build_kit(sr);
        self.pad_banks = build_pad_banks(sr);
        for t in &mut self.tracks {
            t.poly = Poly::new(self.sr, t.kind.min(2), 8);
            t.eq = ThreeBand::new(self.sr);
            t.drum_samples = drums.clone();
        }
        for d in &mut self.decks {
            d.eq = ThreeBand::new(self.sr);
        }
    }

    fn seed_demo(&mut self) {
        // House drums: kick every beat, snare 2/4, hats 8ths.
        let mut drums = Vec::new();
        for b in 0..4 {
            drums.push(MidiNote {
                pitch: 36,
                start: b as f32,
                len: 0.25,
                vel: if b % 2 == 0 { 110 } else { 96 },
            });
            drums.push(MidiNote {
                pitch: 42,
                start: b as f32,
                len: 0.12,
                vel: 70,
            });
            drums.push(MidiNote {
                pitch: 42,
                start: b as f32 + 0.5,
                len: 0.12,
                vel: 88,
            });
        }
        drums.push(MidiNote {
            pitch: 38,
            start: 1.0,
            len: 0.25,
            vel: 108,
        });
        drums.push(MidiNote {
            pitch: 38,
            start: 3.0,
            len: 0.25,
            vel: 108,
        });
        drums.push(MidiNote {
            pitch: 39,
            start: 3.5,
            len: 0.2,
            vel: 90,
        });
        self.tracks[0].clips[0] = Clip {
            kind: ClipKind::Midi,
            name: "House Kit".into(),
            bars: 1.0,
            notes: drums,
            gain: 1.0,
            audio: None,
        };
        self.tracks[1].clips[0] = Clip {
            kind: ClipKind::Midi,
            name: "Bassline".into(),
            bars: 1.0,
            notes: vec![
                MidiNote {
                    pitch: 36,
                    start: 0.0,
                    len: 0.7,
                    vel: 100,
                },
                MidiNote {
                    pitch: 36,
                    start: 0.75,
                    len: 0.2,
                    vel: 80,
                },
                MidiNote {
                    pitch: 43,
                    start: 1.5,
                    len: 0.45,
                    vel: 96,
                },
                MidiNote {
                    pitch: 41,
                    start: 2.5,
                    len: 0.45,
                    vel: 90,
                },
                MidiNote {
                    pitch: 36,
                    start: 3.0,
                    len: 0.4,
                    vel: 100,
                },
                MidiNote {
                    pitch: 38,
                    start: 3.5,
                    len: 0.4,
                    vel: 86,
                },
            ],
            gain: 0.95,
            audio: None,
        };
        self.tracks[2].clips[0] = Clip {
            kind: ClipKind::Midi,
            name: "Stab".into(),
            bars: 2.0,
            notes: vec![
                MidiNote {
                    pitch: 60,
                    start: 0.0,
                    len: 0.45,
                    vel: 78,
                },
                MidiNote {
                    pitch: 64,
                    start: 0.0,
                    len: 0.45,
                    vel: 70,
                },
                MidiNote {
                    pitch: 67,
                    start: 0.0,
                    len: 0.45,
                    vel: 70,
                },
                MidiNote {
                    pitch: 62,
                    start: 4.0,
                    len: 0.45,
                    vel: 74,
                },
                MidiNote {
                    pitch: 65,
                    start: 4.0,
                    len: 0.45,
                    vel: 68,
                },
                MidiNote {
                    pitch: 69,
                    start: 4.0,
                    len: 0.45,
                    vel: 68,
                },
            ],
            gain: 0.7,
            audio: None,
        };
        self.tracks[3].clips[0] = Clip {
            kind: ClipKind::Midi,
            name: "Pad".into(),
            bars: 2.0,
            notes: vec![
                MidiNote {
                    pitch: 48,
                    start: 0.0,
                    len: 7.5,
                    vel: 64,
                },
                MidiNote {
                    pitch: 55,
                    start: 0.0,
                    len: 7.5,
                    vel: 52,
                },
                MidiNote {
                    pitch: 60,
                    start: 0.0,
                    len: 7.5,
                    vel: 48,
                },
            ],
            gain: 0.55,
            audio: None,
        };
        // scene 2 variation
        let mut d2 = self.tracks[0].clips[0].notes.clone();
        d2.push(MidiNote {
            pitch: 46,
            start: 1.75,
            len: 0.3,
            vel: 80,
        });
        self.tracks[0].clips[1] = Clip {
            kind: ClipKind::Midi,
            name: "Fill".into(),
            bars: 1.0,
            notes: d2,
            gain: 1.0,
            audio: None,
        };
    }

    pub fn process(&mut self, out: &mut [f32]) {
        while let Ok(c) = self.cmd_rx.try_recv() {
            self.apply(c);
        }
        let t0 = Instant::now();
        let frames = out.len() / 2;
        let spb = (self.sr as f64) * 60.0 / self.bpm as f64;
        self.delay.time_samples = (spb * 0.75) as f32;
        self.delay.mix = self.fx_wet[0];
        self.reverb.mix = self.fx_wet[1];

        let any_solo = self.tracks.iter().any(|t| t.solo);

        for i in 0..frames {
            if self.playing {
                self.beat += 1.0 / spb;
            }
            let mut l = 0.0f32;
            let mut r = 0.0f32;
            let mut cue_l = 0.0f32;
            let mut cue_r = 0.0f32;

            for ti in 0..self.tracks.len() {
                let (tl, tr, pfl) = self.render_track(ti, any_solo);
                if pfl {
                    cue_l += tl;
                    cue_r += tr;
                }
                l += tl;
                r += tr;
            }
            if !self.scene_fx.slots.is_empty() {
                let (sl, sr) = self.scene_fx.tick_stereo(0.5 * (l + r), self.sr);
                l = sl;
                r = sr;
            }

            let (al, ar) = self.render_deck(0);
            let (bl, br) = self.render_deck(1);
            let (ga, gb) = xfader_gains(self.xfader, self.xfader_curve);
            let dl = al * ga + bl * gb;
            let dr = ar * ga + br * gb;
            let sp = self.sampler_poly.tick(self.sr);
            let (pl, pr) = self.tick_pads();
            l += dl + sp + pl;
            r += dr + sp + pr;
            if self.decks[0].pfl {
                cue_l += al;
                cue_r += ar;
            }
            if self.decks[1].pfl {
                cue_l += bl;
                cue_r += br;
            }

            if self.metronome && self.playing {
                let bi = self.beat.fract();
                let beat_i = self.beat.floor() as i64;
                if beat_i as u8 != self.metro_phase && bi < 0.02 {
                    self.metro_phase = beat_i as u8;
                    let hz = if beat_i % 4 == 0 { 1200.0 } else { 800.0 };
                    let click = (i as f32 * hz / self.sr).sin() * 0.15;
                    l += click;
                    r += click;
                }
            }

            l = self.delay.tick(l);
            r = self.delay.tick(r);
            l = self.reverb.tick(l);
            r = self.reverb.tick(r);

            let cm = self.cue_mix;
            l = l * (1.0 - cm) + cue_l * cm;
            r = r * (1.0 - cm) + cue_r * cm;
            l = limiter(l * self.master);
            r = limiter(r * self.master);
            out[i * 2] = l;
            out[i * 2 + 1] = r;
        }
        let dt = t0.elapsed().as_secs_f32();
        let budget = frames as f32 / self.sr;
        self.cpu_acc = self.cpu_acc * 0.9 + (dt / budget.max(1e-6)) * 0.1;
        self.frames_done += frames as u64;
        if self.frames_done % (self.sr as u64 / 8).max(1) < frames as u64 {
            self.publish_try();
        }
    }

    fn render_track(&mut self, ti: usize, any_solo: bool) -> (f32, f32, bool) {
        let silent = self.tracks[ti].mute || (any_solo && !self.tracks[ti].solo);
        let playing = self.tracks[ti].playing;
        if let Some(p) = playing {
            let scene = p.scene as usize;
            if scene >= SCENES {
                self.tracks[ti].playing = None;
            } else {
                let raw_bars = self.tracks[ti].clips[scene].bars;
                let clip_bars = if raw_bars.is_finite() {
                    raw_bars.clamp(0.25, 256.0)
                } else {
                    1.0
                } as f64;
                let clip_beats = clip_bars * 4.0;
                let local = (self.beat - p.start_beat).rem_euclid(clip_beats);
                let prev = self.tracks[ti]
                    .playing
                    .map(|x| x.last_beat)
                    .unwrap_or(local);
                // trigger notes that crossed
                if self.tracks[ti].clips[scene].kind == ClipKind::Midi && !silent {
                    let kind = self.tracks[ti].kind;
                    let arp = self.tracks[ti]
                        .fx
                        .slots
                        .iter()
                        .any(|s| s.id == fx::FxId::Arp && s.on);
                    if arp {
                        let step = (local * 4.0).floor() as i64;
                        let prev_step = (prev * 4.0).floor() as i64;
                        if step != prev_step {
                            if let Some(old) = self.tracks[ti].arp_note.take() {
                                self.tracks[ti].poly.note_off(old);
                            }
                            let mut seen = [0u64; 4];
                            let mut chord_len = 0usize;
                            for n in &self.tracks[ti].clips[scene].notes {
                                if n.start.is_finite()
                                    && n.len.is_finite()
                                    && local >= n.start as f64
                                    && local < (n.start as f64) + (n.len as f64)
                                {
                                    let p = n.pitch as usize;
                                    let word = p / 64;
                                    let bit = 1u64 << (p % 64);
                                    if (seen[word] & bit) == 0 {
                                        seen[word] |= bit;
                                        chord_len += 1;
                                    }
                                }
                            }
                            if chord_len > 0 {
                                let mut target = step.rem_euclid(chord_len as i64) as usize;
                                let mut pitch = 0u8;
                                for (wi, &word) in seen.iter().enumerate() {
                                    let ones = word.count_ones() as usize;
                                    if target < ones {
                                        let mut bits = word;
                                        for _ in 0..target {
                                            bits &= bits - 1;
                                        }
                                        pitch = (wi * 64 + bits.trailing_zeros() as usize) as u8;
                                        break;
                                    }
                                    target -= ones;
                                }
                                if kind == 0 {
                                    self.trig_drum(ti, pitch, 1.0);
                                } else {
                                    self.tracks[ti].poly.note_on(pitch, 0.9);
                                }
                                self.tracks[ti].arp_note = Some(pitch);
                            }
                        }
                    } else {
                        let n_count = self.tracks[ti].clips[scene].notes.len();
                        for ni in 0..n_count {
                            let n = self.tracks[ti].clips[scene].notes[ni];
                            if crossed(prev, local, n.start as f64, clip_beats) {
                                if kind == 0 {
                                    self.trig_drum(ti, n.pitch, n.vel as f32 / 127.0);
                                } else {
                                    self.tracks[ti].poly.note_on(n.pitch, n.vel as f32 / 127.0);
                                }
                            }
                            let end = n.start as f64 + n.len as f64;
                            if kind != 0 && crossed(prev, local, end, clip_beats) {
                                self.tracks[ti].poly.note_off(n.pitch);
                            }
                        }
                    }
                }
                if let Some(p) = self.tracks[ti].playing.as_mut() {
                    let wrapped = local + 0.0001 < p.last_beat;
                    p.last_beat = local;
                    if wrapped && !p.looping {
                        self.tracks[ti].playing = None;
                    }
                }
            }
        }
        let mut s = 0.0f32;
        if !silent {
            if self.tracks[ti].kind == 0 {
                s += self.tick_drums(ti);
            } else {
                s += self.tracks[ti].poly.tick(self.sr);
            }
            s = self.tracks[ti].eq.tick(s);
            let (fl, fr) = self.tracks[ti].fx.tick_stereo(s, self.sr);
            let g = finite_or(self.tracks[ti].gain, 0.0).clamp(0.0, 1.5);
            let pan = finite_or(self.tracks[ti].pan, 0.0).clamp(-1.0, 1.0);
            let gl = (1.0 - pan.max(0.0)).sqrt() * g;
            let gr = (1.0 + pan.min(0.0)).sqrt() * g;
            self.tracks[ti].meter = self.tracks[ti].meter * 0.93 + s.abs() * 0.07;
            return (fl * gl, fr * gr, false);
        } else if self.tracks[ti].kind != 0 {
            let _ = self.tracks[ti].poly.tick(self.sr);
        }
        let pan = finite_or(self.tracks[ti].pan, 0.0).clamp(-1.0, 1.0);
        let gl = (1.0 - pan.max(0.0)).sqrt();
        let gr = (1.0 + pan.min(0.0)).sqrt();
        self.tracks[ti].meter = self.tracks[ti].meter * 0.93 + s.abs() * 0.07;
        (s * gl, s * gr, false)
    }

    fn trig_drum(&mut self, ti: usize, pitch: u8, vel: f32) {
        let idx = match pitch {
            36 | 35 => 0, // kick
            38 | 40 => 1, // snare
            42 | 44 => 2, // closed hat
            39 | 37 => 3, // clap
            46 => 4,      // open hat
            _ => 5,       // tom
        };
        let slots = &mut self.tracks[ti].drum_pos;
        if let Some(slot) = slots.iter_mut().find(|s| s.is_none()) {
            *slot = Some((idx, 0.0));
        } else if let Some(slot) = slots.first_mut() {
            *slot = Some((idx, 0.0));
        }
        let _ = vel;
    }

    fn tick_drums(&mut self, ti: usize) -> f32 {
        let mut s = 0.0;
        let sr = self.sr as f64;
        let track = &mut self.tracks[ti];
        for slot in track.drum_pos.iter_mut() {
            if let Some((idx, pos)) = slot {
                if !pos.is_finite() {
                    *slot = None;
                    continue;
                }
                let Some(samp) = track.drum_samples.get(*idx) else {
                    *slot = None;
                    continue;
                };
                let (l, _) = samp.at(*pos);
                s += l;
                *pos += samp.sr.max(1) as f64 / sr;
                if *pos >= samp.frames() as f64 {
                    *slot = None;
                }
            }
        }
        s
    }

    fn render_deck(&mut self, di: usize) -> (f32, f32) {
        let sr = self.sr as f64;
        {
            let d = &mut self.decks[di];
            if !d.pos.is_finite() {
                d.pos = 0.0;
            }
            if !d.rate.is_finite() {
                d.rate = 0.0;
            }
            if !d.scratch.is_finite() {
                d.scratch = 0.0;
            }
            if d.sync {
                if let Some(a) = &d.audio {
                    if a.bpm.is_finite() && a.bpm > 1.0 && d.sync_bpm.is_finite() {
                        d.target_rate = (d.sync_bpm / a.bpm).clamp(0.1, 4.0);
                    }
                }
            } else {
                d.target_rate = d.play_rate();
            }
            if d.touching {
                d.rate = d.scratch;
            } else {
                d.rate += (d.target_rate - d.rate) * 0.08;
                d.scratch *= 0.85;
            }
            if d.playing || d.touching {
                d.pos += d.rate as f64
                    * (d.audio.as_ref().map(|a| a.sr.max(1) as f64).unwrap_or(sr) / sr);
            }
            if d.loop_on && d.loop_len.is_finite() && d.loop_len > 1.0 && d.loop_start.is_finite() {
                if d.pos >= d.loop_start + d.loop_len {
                    d.pos = d.loop_start + (d.pos - d.loop_start) % d.loop_len;
                }
                if d.pos < d.loop_start {
                    d.pos = d.loop_start;
                }
            }
            if let Some(a) = &d.audio {
                if !d.pos.is_finite() || d.pos >= a.frames() as f64 {
                    d.pos = 0.0;
                    if !d.loop_on {
                        d.playing = false;
                    }
                }
                if d.pos < 0.0 {
                    d.pos = 0.0;
                }
            }
        }
        let keylock = self.decks[di].keylock;
        let (mut l, mut r) = if keylock {
            self.deck_grain(di, sr)
        } else if let Some(a) = &self.decks[di].audio {
            a.at(self.decks[di].pos)
        } else {
            (0.0, 0.0)
        };
        let g = finite_or(self.decks[di].gain, 0.0).clamp(0.0, 1.5);
        l *= g;
        r *= g;
        l = self.decks[di].eq.tick(l);
        r = self.decks[di].eq.tick(r);
        let f = finite_or(self.decks[di].filter_amt, 0.5).clamp(0.0, 1.0);
        if (f - 0.5).abs() > 0.03 {
            let morph = if f < 0.5 { 0.0 } else { 1.0 };
            let amt = (f - 0.5).abs() * 2.0;
            let cut = 200.0 + amt * 8000.0;
            l = self.decks[di].filter.process(l, cut, 0.4, self.sr, morph);
            r = self.decks[di].filter.process(r, cut, 0.4, self.sr, morph);
        }
        self.decks[di].meter = self.decks[di].meter * 0.9 + ((l.abs() + r.abs()) * 0.5) * 0.1;
        (l, r)
    }

    fn deck_grain(&mut self, di: usize, sr: f64) -> (f32, f32) {
        const G: f32 = 1024.0;
        const HOP: f32 = 512.0;
        let Some(a) = self.decks[di].audio.clone() else {
            return (0.0, 0.0);
        };
        let asr = a.sr.max(1) as f64 / sr;
        let d = &mut self.decks[di];
        if !d.grain_i.is_finite() {
            d.grain_i = 0.0;
        }
        if !d.grain_origin.is_finite() {
            d.grain_origin = d.pos;
        }
        if !d.prev_origin.is_finite() {
            d.prev_origin = d.pos;
        }
        if !d.playing && !d.touching {
            return a.at(d.pos);
        }
        let gi = d.grain_i;
        let (l0, r0) = a.at(d.grain_origin + gi as f64 * asr);
        let (l1, r1) = a.at(d.prev_origin + (gi + HOP) as f64 * asr);
        let w0 = 0.5 - 0.5 * (std::f32::consts::TAU * (gi / G)).cos();
        let w1 = 0.5 - 0.5 * (std::f32::consts::TAU * ((gi + HOP) / G)).cos();
        d.grain_i += 1.0;
        if d.grain_i >= HOP {
            d.prev_origin = d.grain_origin;
            d.grain_origin = d.pos;
            d.grain_i -= HOP;
        }
        (l0 * w0 + l1 * w1, r0 * w0 + r1 * w1)
    }

    fn tick_pads(&mut self) -> (f32, f32) {
        let mut l = 0.0;
        let mut r = 0.0;
        let sr = self.sr as f64;
        for slot in self.pad_voices.iter_mut() {
            if let Some((samp, pos, rate)) = slot {
                if !pos.is_finite() || !rate.is_finite() || *rate <= 0.0 {
                    *slot = None;
                    continue;
                }
                let (a, b) = samp.at(*pos);
                l += a;
                r += b;
                *pos += (*rate as f64) * samp.sr.max(1) as f64 / sr;
                if *pos >= samp.frames() as f64 {
                    *slot = None;
                }
            }
        }
        (l, r)
    }

    pub fn apply(&mut self, c: Command) {
        match c {
            Command::Play => {
                self.playing = true;
            }
            Command::Stop => {
                self.playing = false;
                self.recording = false;
                for t in &mut self.tracks {
                    t.playing = None;
                    for v in &mut t.poly.voices {
                        v.env.off();
                    }
                }
            }
            Command::TogglePlay => {
                if self.playing {
                    self.apply(Command::Stop);
                } else {
                    self.playing = true;
                    // launch scene 0 if nothing running
                    if self.tracks.iter().all(|t| t.playing.is_none()) {
                        self.apply(Command::LaunchScene { scene: 0 });
                    }
                }
            }
            Command::Record => self.recording = !self.recording,
            Command::Tap(t) => {
                self.tap.retain(|x| {
                    t.checked_duration_since(*x)
                        .is_some_and(|d| d < Duration::from_secs(3))
                });
                self.tap.push(t);
                if self.tap.len() >= 2 {
                    let dts: Vec<f32> = self
                        .tap
                        .windows(2)
                        .filter_map(|w| w[1].checked_duration_since(w[0]).map(|d| d.as_secs_f32()))
                        .collect();
                    if !dts.is_empty() {
                        let avg = dts.iter().sum::<f32>() / dts.len() as f32;
                        if avg > 0.2 && avg < 1.5 {
                            self.bpm = (60.0 / avg).clamp(60.0, 200.0);
                        }
                    }
                }
            }
            Command::SetBpm(b) => {
                if b.is_finite() {
                    self.bpm = b.clamp(40.0, 240.0);
                }
            }
            Command::NudgeBpm(d) => {
                if d.is_finite() {
                    self.bpm = (self.bpm + d).clamp(40.0, 240.0);
                }
            }
            Command::LaunchClip { track, scene } => {
                let t = track as usize;
                let s = scene as usize;
                if t < self.tracks.len() && s < SCENES {
                    if !self.tracks[t].clips[s].occupied() {
                        self.tracks[t].playing = None;
                    } else {
                        let q = self.quant.max(0.0) as f64;
                        let start = if q <= 0.0 || !self.playing {
                            self.beat
                        } else {
                            (self.beat / q).ceil() * q
                        };
                        self.tracks[t].playing = Some(PlayingClip {
                            scene,
                            start_beat: start,
                            last_beat: -0.0001,
                            looping: true,
                        });
                        self.playing = true;
                        self.selected_track = t;
                        self.selected_scene = s;
                    }
                }
            }
            Command::LaunchScene { scene } => {
                let s = scene as usize;
                if s >= SCENES {
                    return;
                }
                for t in 0..self.tracks.len() {
                    if self.tracks[t].clips[s].occupied() {
                        self.apply(Command::LaunchClip {
                            track: t as u8,
                            scene,
                        });
                    } else {
                        self.tracks[t].playing = None;
                    }
                }
            }
            Command::StopTrack { track } => {
                if (track as usize) < self.tracks.len() {
                    self.tracks[track as usize].playing = None;
                }
            }
            Command::DeckPlay { deck } => {
                let d = &mut self.decks[deck as usize % DECKS];
                if d.audio.is_none() {
                    return;
                }
                d.playing = !d.playing;
                if d.playing && d.pos < 1.0 {
                    d.pos = d.cue_pos;
                }
                d.grain_origin = d.pos;
                d.prev_origin = d.pos;
                d.grain_i = 0.0;
            }
            Command::DeckCue { deck } => {
                let d = &mut self.decks[deck as usize % DECKS];
                if d.playing {
                    d.playing = false;
                    d.pos = d.cue_pos;
                } else {
                    d.cue_pos = d.pos;
                }
            }
            Command::DeckSync { deck } => {
                let di = deck as usize % DECKS;
                let turning_on = !self.decks[di].sync;
                self.decks[di].sync = turning_on;
                if turning_on {
                    let other = 1 - di;
                    let target_bpm = self.decks[other]
                        .audio
                        .as_ref()
                        .map(|a| safe_bpm(a.bpm) * self.decks[other].pitch_rate())
                        .unwrap_or_else(|| safe_bpm(self.bpm));
                    self.decks[di].sync_bpm = target_bpm;
                }
            }
            Command::DeckJog { deck, delta } => {
                if !delta.is_finite() {
                    return;
                }
                let d = &mut self.decks[deck as usize % DECKS];
                if d.touching || !d.playing {
                    d.pos = (d.pos + delta as f64 * 400.0).max(0.0);
                    d.scratch = (delta * 18.0).clamp(-32.0, 32.0);
                } else {
                    d.rate = (d.target_rate + delta * 0.15).clamp(0.0, 4.0);
                }
            }
            Command::DeckTouch { deck, on } => {
                self.decks[deck as usize % DECKS].touching = on;
                if !on {
                    self.decks[deck as usize % DECKS].scratch = 0.0;
                }
            }
            Command::DeckPitch { deck, value } => {
                if value.is_finite() {
                    self.decks[deck as usize % DECKS].pitch = value.clamp(0.0, 1.0);
                }
            }
            Command::DeckGain { deck, value } => {
                if !value.is_finite() {
                    return;
                }
                let d = &mut self.decks[deck as usize % DECKS];
                d.eq_store[3] = value.clamp(0.0, 1.5);
                if !d.eq_cut[3] {
                    d.gain = d.eq_store[3];
                }
            }
            Command::DeckEq { deck, band, value } => {
                if band >= 3 || !value.is_finite() {
                    return;
                }
                let g = eq_gain(value);
                let d = &mut self.decks[deck as usize % DECKS];
                let bi = band as usize;
                d.eq_store[bi] = g;
                if !d.eq_cut[bi] && (d.eq_solo < 0 || d.eq_solo == band as i8) {
                    match band {
                        0 => d.eq.low_g = g,
                        1 => d.eq.mid_g = g,
                        _ => d.eq.high_g = g,
                    }
                }
            }
            Command::DeckFilter { deck, value } => {
                if value.is_finite() {
                    self.decks[deck as usize % DECKS].filter_amt = value.clamp(0.0, 1.0);
                }
            }
            Command::DeckPfl { deck } => {
                let d = &mut self.decks[deck as usize % DECKS];
                d.pfl = !d.pfl;
            }
            Command::DeckHotCue { deck, pad, del } => {
                let d = &mut self.decks[deck as usize % DECKS];
                let i = pad as usize % HOTCUES;
                if del {
                    d.hotcues[i].set = false;
                } else if d.hotcues[i].set {
                    d.pos = d.hotcues[i].pos;
                    d.playing = true;
                } else {
                    d.hotcues[i] = HotCue {
                        set: true,
                        pos: d.pos,
                    };
                }
            }
            Command::DeckLoop { deck, beats } => {
                if !beats.is_finite() || beats <= 0.0 {
                    return;
                }
                let beats = beats.min(256.0);
                let spb = self.decks[deck as usize % DECKS]
                    .audio
                    .as_ref()
                    .map(|a| a.sr.max(1) as f64 * 60.0 / safe_bpm(a.bpm) as f64)
                    .unwrap_or(self.sr as f64 * 60.0 / safe_bpm(self.bpm) as f64);
                let d = &mut self.decks[deck as usize % DECKS];
                if d.loop_on {
                    d.loop_on = false;
                } else {
                    d.loop_on = true;
                    d.loop_start = d.pos;
                    d.loop_len = (beats as f64 * spb).max(64.0);
                }
            }
            Command::DeckLoopIn { deck } => {
                let spb = self.decks[deck as usize % DECKS]
                    .audio
                    .as_ref()
                    .map(|a| a.sr.max(1) as f64 * 60.0 / safe_bpm(a.bpm) as f64)
                    .unwrap_or(self.sr as f64 * 60.0 / safe_bpm(self.bpm) as f64);
                let q = self.quantize;
                let d = &mut self.decks[deck as usize % DECKS];
                let mut pos = d.pos;
                if q {
                    pos = (pos / spb).round() * spb;
                }
                d.loop_start = pos.max(0.0);
            }
            Command::DeckLoopOut { deck } => {
                let spb = self.decks[deck as usize % DECKS]
                    .audio
                    .as_ref()
                    .map(|a| a.sr.max(1) as f64 * 60.0 / safe_bpm(a.bpm) as f64)
                    .unwrap_or(self.sr as f64 * 60.0 / safe_bpm(self.bpm) as f64);
                let q = self.quantize;
                let d = &mut self.decks[deck as usize % DECKS];
                let mut pos = d.pos;
                if q {
                    pos = (pos / spb).round() * spb;
                }
                d.loop_len = (pos - d.loop_start).abs().max(64.0);
                d.loop_on = true;
            }
            Command::DeckVinyl { deck } => {
                let d = &mut self.decks[deck as usize % DECKS];
                d.vinyl = !d.vinyl;
            }
            Command::DeckKeylock { deck } => {
                let d = &mut self.decks[deck as usize % DECKS];
                d.keylock = !d.keylock;
                d.grain_origin = d.pos;
                d.prev_origin = d.pos;
                d.grain_i = 0.0;
            }
            Command::DeckAudio { deck, audio } => {
                let d = &mut self.decks[deck as usize % DECKS];
                d.title = audio.name.clone();
                d.bpm = safe_bpm(audio.bpm);
                d.pos = 0.0;
                d.cue_pos = 0.0;
                d.playing = false;
                d.hotcues = std::array::from_fn(|_| HotCue {
                    set: false,
                    pos: 0.0,
                });
                d.audio = Some(audio);
            }
            Command::DeckUnload { deck } => {
                let d = &mut self.decks[deck as usize % DECKS];
                d.audio = None;
                d.title.clear();
                d.playing = false;
                d.pos = 0.0;
                d.cue_pos = 0.0;
                d.loop_on = false;
                d.hotcues = std::array::from_fn(|_| HotCue {
                    set: false,
                    pos: 0.0,
                });
            }
            Command::DeckSeek { deck, frac } => {
                if !frac.is_finite() {
                    return;
                }
                let d = &mut self.decks[deck as usize % DECKS];
                let frames = d.audio.as_ref().map(|a| a.frames() as f64).unwrap_or(0.0);
                d.pos = (frac.clamp(0.0, 1.0) as f64 * frames).max(0.0);
                d.cue_pos = d.pos;
            }
            Command::DeckLoadSelected { deck } => {
                let _ = deck;
                // UI resolves the path and sends DeckAudio
            }
            Command::Xfader(v) => {
                if v.is_finite() {
                    self.xfader = v.clamp(0.0, 1.0);
                }
            }
            Command::Master(v) => {
                if v.is_finite() {
                    self.master = v.clamp(0.0, 1.5);
                }
            }
            Command::CueMix(v) => {
                if v.is_finite() {
                    self.cue_mix = v.clamp(0.0, 1.0);
                }
            }
            Command::TrackGain { track, value } => {
                if value.is_finite() && (track as usize) < self.tracks.len() {
                    self.tracks[track as usize].gain = value.clamp(0.0, 1.5);
                }
            }
            Command::TrackPan { track, value } => {
                if value.is_finite() && (track as usize) < self.tracks.len() {
                    self.tracks[track as usize].pan = (value * 2.0 - 1.0).clamp(-1.0, 1.0);
                }
            }
            Command::Mute { track } => {
                if (track as usize) < self.tracks.len() {
                    self.tracks[track as usize].mute = !self.tracks[track as usize].mute;
                }
            }
            Command::Solo { track } => {
                if (track as usize) < self.tracks.len() {
                    self.tracks[track as usize].solo = !self.tracks[track as usize].solo;
                }
            }
            Command::Arm { track } => {
                if (track as usize) < self.tracks.len() {
                    self.tracks[track as usize].armed = !self.tracks[track as usize].armed;
                }
            }
            Command::Browse(v) => {
                if v > 0.55 {
                    self.library_sel = self.library_sel.saturating_add(1);
                } else if v < 0.45 {
                    self.library_sel = self.library_sel.saturating_sub(1);
                }
            }
            Command::Select { track, scene } => {
                self.selected_track = track.min(TRACKS - 1);
                self.selected_scene = scene.min(SCENES - 1);
                self.compose_armed = true;
                let clip = &mut self.tracks[self.selected_track].clips[self.selected_scene];
                if clip.kind == ClipKind::Empty {
                    clip.kind = ClipKind::Midi;
                    clip.name = "Clip".into();
                    clip.bars = 1.0;
                }
            }
            Command::SelectDeck(d) => self.selected_deck = d.min(DECKS - 1),
            Command::SetView(v) => self.view = v,
            Command::LiveNoteOn { note, vel, .. } => {
                let t = self.selected_track;
                if self.tracks[t].kind == 0 {
                    self.trig_drum(t, note, vel as f32 / 127.0);
                } else {
                    self.tracks[t].poly.note_on(note, vel as f32 / 127.0);
                }
                if self.recording && self.playing {
                    let scene = self.selected_scene;
                    if self.tracks[t].clips[scene].kind == ClipKind::Empty {
                        self.tracks[t].clips[scene] = Clip {
                            kind: ClipKind::Midi,
                            name: "Take".into(),
                            bars: 1.0,
                            notes: Vec::new(),
                            gain: 1.0,
                            audio: None,
                        };
                    }
                    if self.tracks[t].clips[scene].kind == ClipKind::Midi {
                        let start =
                            self.beat.fract() as f32 + (self.beat.floor() as i64 % 4) as f32;
                        self.tracks[t].clips[scene].notes.push(MidiNote {
                            pitch: note,
                            start,
                            len: 0.25,
                            vel,
                        });
                    }
                }
            }
            Command::LiveNoteOff { note, .. } => {
                let t = self.selected_track;
                self.tracks[t].poly.note_off(note);
            }
            Command::SetNotes {
                track,
                scene,
                notes,
            } => {
                let t = track as usize;
                let s = scene as usize;
                if t < TRACKS && s < SCENES {
                    if self.tracks[t].clips[s].kind == ClipKind::Empty {
                        self.tracks[t].clips[s].kind = ClipKind::Midi;
                        self.tracks[t].clips[s].name = "Clip".into();
                        self.tracks[t].clips[s].bars = 1.0;
                    }
                    self.tracks[t].clips[s].notes = notes;
                }
            }
            Command::FxWet { slot, value } => {
                if value.is_finite() {
                    self.fx_wet[slot as usize % 3] = value.clamp(0.0, 1.0);
                }
            }
            Command::FxSelect { slot } => {
                let i = slot as usize % 3;
                self.fx_kind[i] = match self.fx_kind[i] {
                    FxKind::Echo => FxKind::Reverb,
                    FxKind::Reverb => FxKind::Filter,
                    FxKind::Filter => FxKind::Echo,
                };
            }
            Command::Quant(q) => {
                if q.is_finite() {
                    self.quant = q.clamp(0.0, 16.0);
                }
            }
            Command::Metronome => self.metronome = !self.metronome,
            Command::LearnCapture { .. } => {}
            Command::ToggleQuant => {
                self.quantize = !self.quantize;
                self.quant = if self.quantize { 1.0 } else { 0.0 };
            }
            Command::DeckLoopDouble { deck } => {
                let fallback_max = self.sr as f64 * 600.0;
                let d = &mut self.decks[deck as usize % DECKS];
                if d.loop_on {
                    let max_len = d
                        .audio
                        .as_ref()
                        .map(|a| a.frames() as f64)
                        .unwrap_or(fallback_max)
                        .max(64.0);
                    d.loop_len = (d.loop_len * 2.0).min(max_len);
                }
            }
            Command::DeckLoopHalf { deck } => {
                let d = &mut self.decks[deck as usize % DECKS];
                if d.loop_on {
                    d.loop_len = (d.loop_len * 0.5).max(64.0);
                }
            }
            Command::DeckReloop { deck } => {
                let spb = self.decks[deck as usize % DECKS]
                    .audio
                    .as_ref()
                    .map(|a| a.sr.max(1) as f64 * 60.0 / safe_bpm(a.bpm) as f64)
                    .unwrap_or(self.sr as f64 * 60.0 / safe_bpm(self.bpm) as f64);
                let q = self.quantize;
                let d = &mut self.decks[deck as usize % DECKS];
                let mut pos = d.pos;
                if q {
                    pos = (pos / spb).round() * spb;
                }
                d.loop_start = pos.max(0.0);
                d.loop_len = 4.0 * 4.0 * spb;
                d.loop_on = true;
            }
            Command::DeckMatch => {
                let fav = if self.xfader <= 0.5 { 0 } else { 1 };
                let oth = 1 - fav;
                let Some(af) = self.decks[fav].audio.clone() else {
                    return;
                };
                let fav_bpm = safe_bpm(af.bpm);
                let target_bpm = fav_bpm * self.decks[fav].pitch_rate();
                self.decks[oth].sync = true;
                self.decks[oth].sync_bpm = target_bpm;
                if self.decks[fav].playing && self.decks[oth].playing {
                    if let Some(ao) = self.decks[oth].audio.clone() {
                        let spb_f = af.sr.max(1) as f64 * 60.0 / fav_bpm as f64;
                        let spb_o = ao.sr.max(1) as f64 * 60.0 / safe_bpm(ao.bpm) as f64;
                        let phase = self.decks[fav].pos.rem_euclid(spb_f) / spb_f;
                        let bar = (self.decks[oth].pos / spb_o).floor();
                        self.decks[oth].pos = ((bar + phase) * spb_o).max(0.0);
                    }
                }
            }
            Command::DeckEqCut { deck, band } => {
                let d = &mut self.decks[deck as usize % DECKS];
                let b = band as usize % 4;
                d.eq_cut[b] = !d.eq_cut[b];
                if b < 3 {
                    let g = if d.eq_cut[b] { 0.0 } else { d.eq_store[b] };
                    match b {
                        0 => d.eq.low_g = g,
                        1 => d.eq.mid_g = g,
                        _ => d.eq.high_g = g,
                    }
                } else {
                    d.gain = if d.eq_cut[3] { 0.0 } else { d.eq_store[3] };
                }
            }
            Command::DeckEqSolo { deck, band } => {
                let d = &mut self.decks[deck as usize % DECKS];
                let b = (band as usize % 4) as i8;
                if d.eq_solo == b {
                    d.eq_solo = -1;
                    d.eq.low_g = if d.eq_cut[0] { 0.0 } else { d.eq_store[0] };
                    d.eq.mid_g = if d.eq_cut[1] { 0.0 } else { d.eq_store[1] };
                    d.eq.high_g = if d.eq_cut[2] { 0.0 } else { d.eq_store[2] };
                } else {
                    d.eq_solo = b;
                    d.eq.low_g = if b == 0 { d.eq_store[0] } else { 0.0 };
                    d.eq.mid_g = if b == 1 { d.eq_store[1] } else { 0.0 };
                    d.eq.high_g = if b == 2 { d.eq_store[2] } else { 0.0 };
                    if b == 3 {
                        d.eq.low_g = d.eq_store[0];
                        d.eq.mid_g = d.eq_store[1];
                        d.eq.high_g = d.eq_store[2];
                    }
                }
            }
            Command::DeckPitchRange { deck } => {
                let d = &mut self.decks[deck as usize % DECKS];
                d.pitch_range = (d.pitch_range + 1) % 3;
            }
            Command::FireClip {
                track,
                scene,
                looping,
            } => {
                if (scene as usize) >= SCENES || (track as usize) >= self.tracks.len() {
                    return;
                }
                self.apply(Command::LaunchClip { track, scene });
                if let Some(p) = self
                    .tracks
                    .get_mut(track as usize)
                    .and_then(|t| t.playing.as_mut())
                {
                    p.looping = looping;
                }
            }
            Command::ToggleScene { scene } => {
                if (scene as usize) >= SCENES {
                    return;
                }
                let active = self
                    .tracks
                    .iter()
                    .any(|t| t.playing.map(|p| p.scene) == Some(scene));
                if active {
                    for t in &mut self.tracks {
                        if t.playing.map(|p| p.scene) == Some(scene) {
                            t.playing = None;
                        }
                    }
                } else {
                    self.apply(Command::LaunchScene { scene });
                }
            }
            Command::RestartScene { scene } => {
                if (scene as usize) >= SCENES {
                    return;
                }
                self.apply(Command::LaunchScene { scene });
            }
            Command::AddScene { scene } => {
                let s = scene as usize;
                if s >= SCENES {
                    return;
                }
                for t in 0..self.tracks.len() {
                    if self.tracks[t].clips[s].occupied() {
                        self.apply(Command::LaunchClip {
                            track: t as u8,
                            scene,
                        });
                    }
                }
            }
            Command::LoadBuiltin { deck, stem } => {
                if let Some(a) = self.builtin.get(stem as usize).and_then(|s| s.clone()) {
                    self.apply(Command::DeckAudio { deck, audio: a });
                }
            }
            Command::SamplerPad { pad, on } => {
                let pitch = sampler_pitch(self.sampler_inst, self.sampler_oct, pad);
                if on {
                    if self.sampler_inst < 0 {
                        if let Some(bank) = self.pad_banks.get(self.sampler_bank) {
                            let samp = bank[pad as usize % 16].clone();
                            let rate = 2f32.powi(i32::from(self.sampler_oct) - 3);
                            self.pad_voices[pad as usize % 16] = Some((samp, 0.0, rate));
                        }
                    } else {
                        self.sampler_poly.note_on(pitch, 0.9);
                        self.tracks[self.selected_track].poly.note_on(pitch, 0.9);
                    }
                    if self.compose_armed || self.recording {
                        let start = (self.beat % 4.0) as f32;
                        let clip = &mut self.tracks[self.selected_track].clips[self.selected_scene];
                        if clip.kind == ClipKind::Empty {
                            clip.kind = ClipKind::Midi;
                            clip.name = "Pad".into();
                            clip.bars = 1.0;
                        }
                        if clip.kind == ClipKind::Midi {
                            clip.notes.push(MidiNote {
                                pitch,
                                start,
                                len: 0.25,
                                vel: 110,
                            });
                        }
                    }
                } else {
                    self.sampler_poly.note_off(pitch);
                    self.tracks[self.selected_track].poly.note_off(pitch);
                }
            }
            Command::SamplerBank(i) => {
                self.sampler_bank = i.min(self.sampler_banks.len().saturating_sub(1))
            }
            Command::SamplerInst(i) => {
                self.sampler_inst = i;
                let kind = if i < 0 { 0 } else { i.min(2) as u8 };
                self.sampler_poly = Poly::new(self.sr, kind, 8);
            }
            Command::SamplerOct(d) => {
                let old = self.sampler_oct;
                self.sampler_oct = self.sampler_oct.saturating_add(d).clamp(1, 7);
                let dn = (i16::from(self.sampler_oct) - i16::from(old)) * 12;
                if dn != 0 {
                    let bump = |voices: &mut [crate::engine::dsp::Voice]| {
                        for v in voices {
                            if v.env.active() {
                                v.note = (i16::from(v.note) + dn).clamp(0, 127) as u8;
                            }
                        }
                    };
                    bump(&mut self.sampler_poly.voices);
                    bump(&mut self.tracks[self.selected_track].poly.voices);
                    let rate = 2f32.powi(i32::from(self.sampler_oct) - 3);
                    for (_, _, r) in self.pad_voices.iter_mut().flatten() {
                        *r = rate;
                    }
                }
            }
            Command::OpenFxTrack(t) => {
                if (t as usize) >= TRACKS {
                    return;
                }
                self.fx_view = if self.fx_view == t as i16 {
                    -1
                } else {
                    t as i16
                };
            }
            Command::OpenFxScene(s) => {
                if (s as usize) >= SCENES {
                    return;
                }
                let id = 100 + s as i16;
                self.fx_view = if self.fx_view == id { -1 } else { id };
            }
            Command::CloseFx => self.fx_view = -1,
            Command::FxAdd(kind) => {
                let id = *fx::FxId::all()
                    .get(kind as usize)
                    .unwrap_or(&fx::FxId::Delay);
                self.active_chain().slots.push(fx::FxSlot::new(id));
            }
            Command::FxToggle(slot) => {
                let c = self.active_chain();
                if let Some(s) = c.slots.get_mut(slot) {
                    s.on = !s.on;
                }
            }
            Command::FxMix { slot, value } => {
                if !value.is_finite() {
                    return;
                }
                let c = self.active_chain();
                if let Some(s) = c.slots.get_mut(slot) {
                    s.mix = value.clamp(0.0, 1.0);
                }
            }
            Command::FxParam { slot, p, value } => {
                if !value.is_finite() {
                    return;
                }
                let c = self.active_chain();
                if let Some(s) = c.slots.get_mut(slot) {
                    s.p[p as usize % 4] = value.clamp(0.0, 1.0);
                }
            }
        }
    }

    fn active_chain(&mut self) -> &mut fx::FxChain {
        if self.fx_view >= 0 && self.fx_view < TRACKS as i16 {
            &mut self.tracks[self.fx_view as usize].fx
        } else {
            &mut self.scene_fx
        }
    }

    pub fn publish(&self) {
        let mut guard = self.snap.lock();
        self.write_snapshot(&mut guard);
    }

    pub fn publish_try(&self) {
        if let Some(mut guard) = self.snap.try_lock() {
            self.write_snapshot(&mut guard);
        }
    }

    fn write_snapshot(&self, guard: &mut Snapshot) {
        let mut tracks = Vec::with_capacity(TRACKS);
        for t in &self.tracks {
            tracks.push(TrackSnap {
                name: t.name.clone(),
                gain: t.gain,
                pan: t.pan,
                mute: t.mute,
                solo: t.solo,
                armed: t.armed,
                meter: t.meter,
                playing_scene: t.playing.map(|p| p.scene as i8).unwrap_or(-1),
                clip_progress: t
                    .playing
                    .and_then(|p| {
                        let clip = t.clips.get(p.scene as usize)?;
                        let bars = if clip.bars.is_finite() {
                            clip.bars.clamp(0.25, 256.0)
                        } else {
                            1.0
                        };
                        let len = (bars * 4.0) as f64;
                        Some(((self.beat - p.start_beat).rem_euclid(len) / len) as f32)
                    })
                    .unwrap_or(0.0),
                clip_looping: t.playing.map(|p| p.looping).unwrap_or(false),
                clips: t
                    .clips
                    .iter()
                    .map(|c| ClipSnap {
                        kind: match c.kind {
                            ClipKind::Empty => 0,
                            ClipKind::Midi => 1,
                            ClipKind::Audio => 2,
                        },
                        name: c.name.clone(),
                        bars: c.bars,
                    })
                    .collect(),
            });
        }
        let decks = self
            .decks
            .iter()
            .map(|d| DeckSnap {
                title: d.title.clone(),
                playing: d.playing,
                pos: d.pos,
                frames: d.audio.as_ref().map(|a| a.frames() as f64).unwrap_or(0.0),
                bpm: d.bpm,
                pitch: d.pitch,
                gain: d.gain,
                eq: [d.eq.low_g, d.eq.mid_g, d.eq.high_g],
                filter: d.filter_amt,
                vinyl: d.vinyl,
                sync: d.sync,
                keylock: d.keylock,
                pfl: d.pfl,
                loop_on: d.loop_on,
                hotcues: std::array::from_fn(|i| d.hotcues[i].set),
                meter: d.meter,
                peaks: d
                    .audio
                    .as_ref()
                    .map(|a| Arc::clone(&a.peaks))
                    .unwrap_or_default(),
                duration: d
                    .audio
                    .as_ref()
                    .map(|a| {
                        if a.sr == 0 {
                            0.0
                        } else {
                            a.frames() as f32 / a.sr as f32
                        }
                    })
                    .unwrap_or(0.0),
                eq_cut: d.eq_cut,
                eq_solo: d.eq_solo,
                pitch_range: d.pitch_range,
            })
            .collect();
        let bar = ((self.beat / 4.0).floor().max(0.0) as u32).saturating_add(1);
        let midi = std::mem::take(&mut guard.midi);
        *guard = Snapshot {
            playing: self.playing,
            recording: self.recording,
            bpm: self.bpm,
            beat: self.beat,
            bar,
            beat_in_bar: (self.beat % 4.0) as f32,
            master: self.master,
            xfader: self.xfader,
            cue_mix: self.cue_mix,
            view: match self.view {
                View::Session => 0,
                View::Arrange => 1,
                View::Compose => 2,
            },
            selected_track: self.selected_track,
            selected_scene: self.selected_scene,
            selected_deck: self.selected_deck,
            tracks,
            decks,
            midi,
            cpu: self.cpu_acc,
            fx_wet: self.fx_wet,
            metronome: self.metronome,
            quant: self.quant,
            quantize: self.quantize,
            sampler_bank: self.sampler_bank,
            sampler_inst: self.sampler_inst,
            sampler_oct: self.sampler_oct,
            sampler_banks: self.sampler_banks.clone(),
            fx_view: self.fx_view,
            fx_slots: {
                let chain = if self.fx_view >= 0 && self.fx_view < TRACKS as i16 {
                    &self.tracks[self.fx_view as usize].fx
                } else {
                    &self.scene_fx
                };
                chain
                    .slots
                    .iter()
                    .map(|s| (s.id.name().to_string(), s.on, s.mix, s.p))
                    .collect()
            },
        };
    }

    pub fn process_interleaved(&mut self, data: &mut [f32], ch: usize) {
        let ch = ch.max(1);
        let frames = data.len() / ch;
        let need = frames * 2;
        let mut tmp = std::mem::take(&mut self.scratch);
        if tmp.len() < need {
            tmp.resize(need, 0.0);
        }
        tmp[..need].fill(0.0);
        self.process(&mut tmp[..need]);
        for i in 0..frames {
            let l = tmp[i * 2];
            let r = tmp[i * 2 + 1];
            if ch == 1 {
                data[i] = 0.5 * (l + r);
            } else {
                data[i * ch] = l;
                data[i * ch + 1] = r;
                for c in 2..ch {
                    data[i * ch + c] = 0.0;
                }
            }
        }
        self.scratch = tmp;
    }
}

fn crossed(prev: f64, now: f64, t: f64, len: f64) -> bool {
    if !prev.is_finite() || !now.is_finite() || !t.is_finite() || !len.is_finite() || len <= 0.0 {
        return false;
    }
    let t = t.rem_euclid(len);
    if now >= prev {
        prev <= t && t < now
    } else {
        // wrapped
        prev <= t || t < now
    }
}

fn sampler_pitch(inst: i8, oct: i8, pad: u8) -> u8 {
    let _ = inst;
    let pad = pad.min(15);
    let col = (pad % 8) as usize;
    let sharp = pad >= 8;
    let bottom = [0, 2, 3, 5, 7, 8, 10, 12];
    let has_sharp = [true, false, true, true, false, true, true, false];
    let base = 21 + i32::from(oct) * 12;
    let mut n = base + bottom[col];
    if sharp && has_sharp[col] {
        n += 1;
    }
    n.clamp(0, 127) as u8
}

fn eq_gain(v: f32) -> f32 {
    // 0 = kill, 0.5 = unity, 1 = +12dB-ish
    let v = finite_or(v, 0.5).clamp(0.0, 1.0);
    if v <= 0.5 {
        (v * 2.0).powf(1.4)
    } else {
        1.0 + (v - 0.5) * 2.4
    }
}

fn splat(buf: &mut [f32], at: usize, samp: &Sample, vel: f32) {
    let n = samp.frames();
    for i in 0..n {
        let dst = at + i;
        if dst * 2 + 1 >= buf.len() {
            break;
        }
        let (l, r) = samp.at(i as f64);
        buf[dst * 2] += l * vel;
        buf[dst * 2 + 1] += r * vel;
    }
}

const MAX_BUILTIN_CACHE_ENTRIES: usize = 8;

struct BoundedCache<K, V> {
    entries: Mutex<Vec<(K, V)>>,
    max_entries: usize,
}

impl<K: PartialEq, V: Clone> BoundedCache<K, V> {
    fn new(max_entries: usize) -> Self {
        Self {
            entries: Mutex::new(Vec::new()),
            max_entries: max_entries.max(1),
        }
    }

    fn get_or_insert_with<F>(&self, key: K, cacheable: bool, build: F) -> V
    where
        F: FnOnce() -> V,
    {
        if !cacheable {
            return build();
        }
        {
            let mut guard = self.entries.lock();
            if let Some(idx) = guard.iter().position(|(k, _)| *k == key) {
                guard[idx..].rotate_left(1);
                return guard[guard.len() - 1].1.clone();
            }
        }
        let built = build();
        let mut dropped: Option<V> = None;
        let result = {
            let mut guard = self.entries.lock();
            if let Some(idx) = guard.iter().position(|(k, _)| *k == key) {
                guard[idx..].rotate_left(1);
                dropped = Some(built);
                guard[guard.len() - 1].1.clone()
            } else {
                if guard.len() >= self.max_entries {
                    dropped = Some(guard.remove(0).1);
                }
                guard.push((key, built.clone()));
                built
            }
        };
        drop(dropped);
        result
    }

    #[cfg(test)]
    fn len(&self) -> usize {
        self.entries.lock().len()
    }
}

type StemPair = (Arc<Sample>, Arc<Sample>);
type PadBanks = Vec<[Arc<Sample>; 16]>;
type DrumKit = [Arc<Sample>; 6];

fn demo_stems(sr: u32, bpm: f32) -> StemPair {
    static CACHE: OnceLock<BoundedCache<(u32, u32), StemPair>> = OnceLock::new();
    let eff_sr = sr.min(384_000);
    let eff_bpm = safe_bpm(bpm);
    let cacheable = (1..=384_000).contains(&sr) && bpm.is_finite() && (40.0..=240.0).contains(&bpm);
    let key = (eff_sr, eff_bpm.to_bits());
    CACHE
        .get_or_init(|| BoundedCache::new(MAX_BUILTIN_CACHE_ENTRIES))
        .get_or_insert_with(key, cacheable, || {
            let spb = eff_sr as f64 * 60.0 / eff_bpm as f64;
            let frames = (spb * 16.0) as usize;
            let kit = build_kit(sr);
            let mut drums = vec![0.0f32; frames * 2];
            let mut harm = vec![0.0f32; frames * 2];
            for b in 0..16 {
                let t = b as f64;
                splat(
                    &mut drums,
                    (t * spb) as usize,
                    &kit[0],
                    if b % 2 == 0 { 1.0 } else { 0.86 },
                );
                splat(&mut drums, (t * spb) as usize, &kit[2], 0.5);
                splat(&mut drums, ((t + 0.5) * spb) as usize, &kit[2], 0.68);
                if b % 4 == 1 || b % 4 == 3 {
                    splat(&mut drums, (t * spb) as usize, &kit[1], 0.95);
                }
            }
            splat(&mut drums, (14.5 * spb) as usize, &kit[3], 0.8);
            splat(&mut drums, (15.0 * spb) as usize, &kit[4], 0.55);

            let bass = [
                (0.0f32, 36u8, 0.7f32, 100u8),
                (0.75, 36, 0.2, 80),
                (1.5, 43, 0.45, 96),
                (2.5, 41, 0.45, 90),
                (3.0, 36, 0.4, 100),
                (3.5, 38, 0.4, 86),
            ];
            let mut events: Vec<(usize, bool, u8, f32)> = Vec::new();
            for bar in 0..4 {
                for (st, pitch, len, vel) in bass {
                    let on = ((bar as f64 * 4.0 + st as f64) * spb) as usize;
                    let off = on + (len as f64 * spb) as usize;
                    events.push((on, true, pitch, vel as f32 / 127.0));
                    events.push((off.min(frames.saturating_sub(1)), false, pitch, 0.0));
                }
                let pad_on = (bar as f64 * 4.0 * spb) as usize;
                events.push((pad_on, true, 48, 0.35));
                events.push((pad_on, true, 55, 0.28));
                events.push((
                    (((bar as f64 * 4.0 + 3.9) * spb) as usize).min(frames.saturating_sub(1)),
                    false,
                    48,
                    0.0,
                ));
                events.push((
                    (((bar as f64 * 4.0 + 3.9) * spb) as usize).min(frames.saturating_sub(1)),
                    false,
                    55,
                    0.0,
                ));
            }
            events.sort_by_key(|e| e.0);
            let mut bass_poly = Poly::new(eff_sr as f32, 0, 8);
            let mut pad_poly = Poly::new(eff_sr as f32, 2, 4);
            let mut ei = 0;
            for i in 0..frames {
                while ei < events.len() && events[ei].0 == i {
                    let (_f, on, pitch, vel) = events[ei];
                    if on {
                        if pitch < 45 {
                            bass_poly.note_on(pitch, vel);
                        } else {
                            pad_poly.note_on(pitch, vel);
                        }
                    } else if pitch < 45 {
                        bass_poly.note_off(pitch);
                    } else {
                        pad_poly.note_off(pitch);
                    }
                    ei += 1;
                }
                let s = bass_poly.tick(eff_sr as f32) * 1.1 + pad_poly.tick(eff_sr as f32) * 0.7;
                harm[i * 2] += s;
                harm[i * 2 + 1] += s;
            }

            let mk = |name: &str, data: Vec<f32>| {
                let peaks = Arc::new(peaks_3band(&data, 2, 2048));
                Arc::new(Sample {
                    name: name.into(),
                    sr: eff_sr,
                    ch: 2,
                    bpm: eff_bpm,
                    peaks,
                    path: format!("builtin:{name}"),
                    data,
                })
            };
            (mk("Drums (session)", drums), mk("Harmony (session)", harm))
        })
}

fn mk_samp(name: &str, sr: u32, data: Vec<f32>) -> Arc<Sample> {
    let peaks = Arc::new(peaks_3band(&data, 1, 64));
    Arc::new(Sample {
        name: name.into(),
        sr,
        ch: 1,
        bpm: 120.0,
        peaks,
        path: format!("builtin:{name}"),
        data,
    })
}

fn build_pad_banks(sr: u32) -> PadBanks {
    static CACHE: OnceLock<BoundedCache<u32, PadBanks>> = OnceLock::new();
    let eff_sr = sr.min(384_000);
    let cacheable = (1..=384_000).contains(&sr);
    CACHE
        .get_or_init(|| BoundedCache::new(MAX_BUILTIN_CACHE_ENTRIES))
        .get_or_insert_with(eff_sr, cacheable, || {
            let kit_kinds = [0u8, 1, 2, 3, 4, 5, 0, 1, 2, 3, 4, 5, 0, 1, 2, 3];
            let kit_pitch = [
                1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 0.84, 1.12, 1.26, 0.9, 0.75, 1.2, 0.7, 1.35, 1.5,
                0.62,
            ];
            let perc_kinds = [5u8, 5, 3, 3, 2, 4, 5, 2, 3, 4, 5, 2, 4, 3, 5, 2];
            let perc_pitch = [
                0.7, 0.85, 1.0, 1.2, 1.4, 0.8, 1.1, 1.6, 0.65, 0.95, 1.3, 1.8, 0.55, 1.15, 0.78,
                1.45,
            ];
            let hit_kinds = [4u8, 3, 1, 0, 4, 3, 1, 5, 4, 0, 3, 1, 4, 5, 0, 2];
            let hit_pitch = [
                0.5, 0.7, 0.9, 0.6, 0.8, 1.1, 1.3, 0.75, 0.45, 1.0, 1.25, 0.85, 0.55, 1.4, 0.95,
                1.7,
            ];
            let kit = build_kit(sr);
            let mk_bank = |kinds: [u8; 16], pitch: [f32; 16], prefix: &str| {
                std::array::from_fn(|i| {
                    let data = resample_mono(&kit[kinds[i] as usize].data, pitch[i]);
                    mk_samp(&format!("{prefix}-{i}"), eff_sr, data)
                })
            };
            vec![
                mk_bank(kit_kinds, kit_pitch, "kit"),
                mk_bank(perc_kinds, perc_pitch, "perc"),
                mk_bank(hit_kinds, hit_pitch, "hit"),
            ]
        })
}

fn build_kit(sr: u32) -> DrumKit {
    static CACHE: OnceLock<BoundedCache<u32, DrumKit>> = OnceLock::new();
    let eff_sr = sr.min(384_000);
    let cacheable = (1..=384_000).contains(&sr);
    CACHE
        .get_or_init(|| BoundedCache::new(MAX_BUILTIN_CACHE_ENTRIES))
        .get_or_insert_with(eff_sr, cacheable, || {
            let names = ["Kick", "Snare", "Hat", "Clap", "OpenHat", "Tom"];
            std::array::from_fn(|i| {
                let data = synth_drum(i as u8, eff_sr);
                let peaks = Arc::new(peaks_3band(&data, 1, 128));
                Arc::new(Sample {
                    name: names[i].into(),
                    sr: eff_sr,
                    ch: 1,
                    bpm: detect_bpm(&data, 1, eff_sr),
                    peaks,
                    path: format!("builtin:{names}", names = names[i]),
                    data,
                })
            })
        })
}

pub struct Engine {
    pub cmd: crossbeam_channel::Sender<Command>,
    pub snap: Arc<Mutex<Snapshot>>,
    pub midi: midi::MidiHub,
    audio: Option<audio::AudioOut>,
    audio_error: Option<String>,
    silent_stop: Option<Arc<AtomicBool>>,
    silent_thread: Option<std::thread::JoinHandle<()>>,
    pub rt: Arc<Mutex<RtEngine>>,
}

impl Engine {
    pub fn start() -> anyhow::Result<Self> {
        let (tx, rx) = crossbeam_channel::bounded(256);
        let snap = Arc::new(Mutex::new(Snapshot::default()));
        let rt = Arc::new(Mutex::new(RtEngine::new(48000.0, rx, snap.clone())));
        let (audio, audio_error, silent_stop, silent_thread) = match audio::start(rt.clone()) {
            Ok(out) => (Some(out), None, None, None),
            Err(err) => {
                let msg = err.to_string();
                eprintln!("warning: audio output unavailable ({msg}); starting in silent mode");
                rt.lock().set_sample_rate(48000);
                let (stop, handle) = spawn_silent_ticker(rt.clone());
                (None, Some(msg), Some(stop), handle)
            }
        };
        let midi = midi::MidiHub::start(tx.clone());
        snap.lock().midi = midi
            .devices
            .lock()
            .iter()
            .map(|d| format!("{} · {}", d.name, d.map))
            .collect();
        Ok(Self {
            cmd: tx,
            snap,
            midi,
            audio,
            audio_error,
            silent_stop,
            silent_thread,
            rt,
        })
    }

    #[cfg(test)]
    pub fn start_silent_for_test() -> Self {
        let (tx, rx) = crossbeam_channel::bounded(256);
        let snap = Arc::new(Mutex::new(Snapshot::default()));
        let rt = Arc::new(Mutex::new(RtEngine::new(48000.0, rx, snap.clone())));
        let (stop, handle) = spawn_silent_ticker(rt.clone());
        let midi = midi::MidiHub::start(tx.clone());
        Self {
            cmd: tx,
            snap,
            midi,
            audio: None,
            audio_error: Some("test silent mode".into()),
            silent_stop: Some(stop),
            silent_thread: handle,
            rt,
        }
    }

    pub fn try_send_command(&self, c: Command) -> Result<(), &'static str> {
        dispatch_rt_command(&self.rt, &self.cmd, c, None)
    }

    pub fn send(&self, c: Command) {
        let _ = self.try_send_command(c);
    }

    pub fn audio_active(&self) -> bool {
        self.audio.is_some()
    }

    pub fn audio_error(&self) -> Option<&str> {
        self.audio_error.as_deref()
    }

    pub fn snapshot(&self) -> Snapshot {
        let mut s = self.snap.lock().clone();
        s.midi = self
            .midi
            .devices
            .lock()
            .iter()
            .map(|d| format!("{} · {}", d.name, d.map))
            .collect();
        s
    }

    #[allow(dead_code)]
    pub fn notes(&self, track: usize, scene: usize) -> Vec<MidiNote> {
        self.rt
            .lock()
            .tracks
            .get(track)
            .and_then(|t| t.clips.get(scene))
            .map(|c| c.notes.clone())
            .unwrap_or_default()
    }

    pub fn sr(&self) -> u32 {
        self.audio.as_ref().map(|a| a.sr).unwrap_or(48000)
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        if let Some(stop) = self.silent_stop.take() {
            stop.store(true, Ordering::Relaxed);
        }
        if let Some(handle) = self.silent_thread.take() {
            let _ = handle.join();
        }
    }
}

pub fn dispatch_rt_command(
    rt: &Mutex<RtEngine>,
    cmd: &crossbeam_channel::Sender<Command>,
    c: Command,
    wait: Option<Duration>,
) -> Result<(), &'static str> {
    let guard = match wait {
        Some(timeout) => rt.try_lock_for(timeout),
        None => rt.try_lock(),
    };
    if let Some(mut e) = guard {
        // Preserve FIFO command ordering by draining queued commands first.
        while let Ok(prev) = e.cmd_rx.try_recv() {
            e.apply(prev);
        }
        e.apply(c);
        e.publish();
        Ok(())
    } else {
        cmd.try_send(c).map_err(|_| "engine command queue full")
    }
}

fn spawn_silent_ticker(
    rt: Arc<Mutex<RtEngine>>,
) -> (Arc<AtomicBool>, Option<std::thread::JoinHandle<()>>) {
    let stop = Arc::new(AtomicBool::new(false));
    let stop_c = Arc::clone(&stop);
    let handle = std::thread::Builder::new()
        .name("omatainer-silent".into())
        .spawn(move || {
            const TICK_MS: u64 = 20;
            const FRAMES: usize = 960;
            let mut scratch = vec![0.0f32; FRAMES * 2];
            while !stop_c.load(Ordering::Relaxed) {
                {
                    let mut e = rt.lock();
                    let mut had_cmd = false;
                    while let Ok(c) = e.cmd_rx.try_recv() {
                        e.apply(c);
                        had_cmd = true;
                    }
                    let active = e.playing || e.decks.iter().any(|d| d.playing || d.touching);
                    if active {
                        scratch.fill(0.0);
                        e.process(&mut scratch);
                        e.publish();
                    } else if had_cmd {
                        e.publish();
                    }
                }
                std::thread::sleep(Duration::from_millis(TICK_MS));
            }
        })
        .ok();
    (stop, handle)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn demo_makes_sound() {
        let (tx, rx) = crossbeam_channel::bounded(16);
        let snap = Arc::new(Mutex::new(Snapshot::default()));
        let mut rt = RtEngine::new(48000.0, rx, snap);
        drop(tx);
        rt.apply(Command::LaunchScene { scene: 0 });
        rt.playing = true;
        let mut buf = vec![0.0f32; 48000 * 2];
        rt.process(&mut buf);
        let energy: f32 = buf.iter().map(|x| x * x).sum();
        assert!(energy > 10.0, "expected audible demo, energy={energy}");
    }

    #[test]
    fn xfader_extremes() {
        let (a, b) = xfader_gains(0.0, 0.35);
        assert!(a > 0.9 && b < 0.05);
        let (a, b) = xfader_gains(1.0, 0.35);
        assert!(b > 0.9 && a < 0.05);
    }

    #[test]
    fn demo_stems_are_audible() {
        let (a, b) = demo_stems(48000, 124.0);
        let ea: f32 = a.data.iter().map(|x| x * x).sum();
        let eb: f32 = b.data.iter().map(|x| x * x).sum();
        assert!(ea > 10.0, "drum stem silent {ea}");
        assert!(eb > 1.0, "harmony stem silent {eb}");
        assert!(!a.peaks.is_empty());
    }

    fn engine() -> RtEngine {
        let (_tx, rx) = crossbeam_channel::bounded(8);
        RtEngine::new(48000.0, rx, Arc::new(Mutex::new(Snapshot::default())))
    }

    fn zcr(buf: &[f32]) -> f32 {
        buf.chunks(2)
            .zip(buf.chunks(2).skip(1))
            .filter(|(a, b)| a[0] * b[0] < 0.0)
            .count() as f32
    }

    fn deck_b_at(lock: bool, pitch: f32) -> Vec<f32> {
        let mut rt = engine();
        rt.xfader = 1.0;
        rt.decks[0].playing = false;
        rt.decks[1].playing = true;
        rt.decks[1].keylock = lock;
        rt.decks[1].pitch_range = 2;
        rt.decks[1].pitch = pitch;
        rt.decks[1].grain_origin = rt.decks[1].pos;
        rt.decks[1].prev_origin = rt.decks[1].pos;
        rt.decks[1].grain_i = 0.0;
        let mut buf = vec![0.0f32; 48000];
        rt.process(&mut buf);
        buf
    }

    /// C1: keylock at two fader rates keeps zero-crossing rate closer than unlocked.
    #[test]
    fn contract_pitch_lock_preserves_pitch() {
        let u_lo = zcr(&deck_b_at(false, 0.15));
        let u_hi = zcr(&deck_b_at(false, 0.85));
        let l_lo = zcr(&deck_b_at(true, 0.15));
        let l_hi = zcr(&deck_b_at(true, 0.85));
        let unlocked_ratio = (u_lo / u_hi.max(1.0) - 1.0).abs();
        let locked_ratio = (l_lo / l_hi.max(1.0) - 1.0).abs();
        assert!(
            locked_ratio < unlocked_ratio * 0.7 || locked_ratio < 0.12,
            "keylock should keep pitch closer: lock={locked_ratio} free={unlocked_ratio} zcr lock={l_lo}/{l_hi} free={u_lo}/{u_hi}"
        );
        assert!(
            l_lo > 20.0 && l_hi > 20.0,
            "keylock produced silence zcr={l_lo}/{l_hi}"
        );
    }

    /// C2: match arms unfavored rate to favored pitched BPM and does not jump favored pos.
    #[test]
    fn contract_match_follows_favored_bpm() {
        let mut rt = engine();
        rt.xfader = 0.2;
        rt.decks[0].playing = true;
        rt.decks[0].pitch_range = 2;
        rt.decks[0].pitch = 0.7;
        rt.decks[1].playing = true;
        let fav_pos = rt.decks[0].pos;
        let fav_bpm = rt.decks[0].audio.as_ref().unwrap().bpm * rt.decks[0].pitch_rate();
        rt.apply(Command::DeckMatch);
        assert!(rt.decks[1].sync);
        assert!(
            (rt.decks[1].sync_bpm - fav_bpm).abs() < 0.5,
            "sync_bpm={} favored pitched={}",
            rt.decks[1].sync_bpm,
            fav_bpm
        );
        assert!(
            (rt.decks[0].pos - fav_pos).abs() < 1.0,
            "favored playhead jumped"
        );
        rt.xfader = 0.8;
        rt.apply(Command::DeckMatch);
        let fav_b = rt.decks[1].audio.as_ref().unwrap().bpm * rt.decks[1].pitch_rate();
        assert!((rt.decks[0].sync_bpm - fav_b).abs() < 0.5);
    }

    /// C3: three banks of 16 distinct samples; switching banks changes pad 0's buffer.
    #[test]
    fn contract_banks_sixteen_distinct() {
        let banks = build_pad_banks(22050);
        assert_eq!(banks.len(), 3);
        assert!(banks[0][0].name.starts_with("kit"));
        assert!(banks[1][0].name.starts_with("perc"));
        assert!(banks[2][0].name.starts_with("hit"));
        for (bi, bank) in banks.iter().enumerate() {
            assert_eq!(bank.len(), 16);
            let e0: f32 = bank[0].data.iter().map(|x| x * x).sum();
            let e7: f32 = bank[7].data.iter().map(|x| x * x).sum();
            assert!(e0 > 0.1 && e7 > 0.1, "bank {bi} silent");
            assert!(
                (bank[0].data.len() as i32 - bank[7].data.len() as i32).abs() > 10,
                "bank {bi} pads 0 and 7 look like the same buffer"
            );
        }
        let mut rt = engine();
        rt.apply(Command::SamplerPad { pad: 0, on: true });
        let kit = rt.pad_voices[0].as_ref().unwrap().0.name.clone();
        rt.apply(Command::SamplerPad { pad: 0, on: false });
        rt.pad_voices[0] = None;
        rt.apply(Command::SamplerBank(1));
        rt.apply(Command::SamplerPad { pad: 0, on: true });
        let perc = rt.pad_voices[0].as_ref().unwrap().0.name.clone();
        assert_ne!(
            kit, perc,
            "bank switch must change pad 0 sample ({kit} vs {perc})"
        );
    }

    /// C4: down=on / up=off; octave doubles sample rate and transposes held notes.
    #[test]
    fn contract_held_pads_and_octave() {
        let mut rt = engine();
        rt.apply(Command::SamplerPad { pad: 0, on: true });
        assert!(
            rt.pad_voices[0].is_some(),
            "sample pad down must start a voice"
        );
        let r0 = rt.pad_voices[0].as_ref().unwrap().2;
        rt.apply(Command::SamplerPad { pad: 0, on: false });
        assert!(
            rt.pad_voices[0].is_some(),
            "one-shot may ring after release"
        );
        rt.apply(Command::SamplerOct(1));
        assert!((rt.pad_voices[0].as_ref().unwrap().2 / r0 - 2.0).abs() < 1e-4);

        let mut rt = engine();
        rt.apply(Command::SamplerInst(1));
        rt.apply(Command::SamplerPad { pad: 3, on: true });
        assert!(
            rt.sampler_poly
                .voices
                .iter()
                .any(|v| matches!(v.env.stage, 1..=3)),
            "instrument pad down must hold a voice"
        );
        let note = rt
            .sampler_poly
            .voices
            .iter()
            .find(|v| matches!(v.env.stage, 1..=3))
            .unwrap()
            .note;
        rt.apply(Command::SamplerOct(1));
        let note2 = rt
            .sampler_poly
            .voices
            .iter()
            .find(|v| v.env.active())
            .unwrap()
            .note;
        assert_eq!(note2, note + 12);
        rt.apply(Command::SamplerPad { pad: 3, on: false });
        assert!(
            rt.sampler_poly
                .voices
                .iter()
                .all(|v| v.env.stage == 0 || v.env.stage == 4),
            "instrument pad up must release, not stay gated"
        );
    }

    /// C5: shift-click (Select) arms compose; pads write into that empty cell.
    #[test]
    fn contract_pad_writes_empty_clip() {
        let mut rt = engine();
        assert!(!rt.tracks[4].clips[3].occupied());
        rt.apply(Command::SamplerPad { pad: 0, on: true });
        assert!(
            !rt.tracks[4].clips[3].occupied(),
            "pads must not scribble until compose is armed"
        );
        rt.apply(Command::Select { track: 4, scene: 3 });
        assert_eq!(rt.tracks[4].clips[3].kind, ClipKind::Midi);
        rt.apply(Command::SamplerPad { pad: 2, on: true });
        assert!(!rt.tracks[4].clips[3].notes.is_empty());
    }

    /// C6: spread makes L != R; balance at 0 is left-heavy; EQ3/5/8 differ; arp steps a chord.
    #[test]
    fn contract_spread_and_balance_are_stereo() {
        let mut chain = fx::FxChain::new(48000.0);
        chain.slots.push(fx::FxSlot::new(fx::FxId::Spread));
        chain.slots[0].p[0] = 1.0;
        chain.slots[0].mix = 1.0;
        let (l, r) = chain.tick_stereo(0.8, 48000.0);
        assert!((l - r).abs() > 1e-6, "spread should decorrelate L/R");
        let mut chain = fx::FxChain::new(48000.0);
        chain.slots.push(fx::FxSlot::new(fx::FxId::Balance));
        chain.slots[0].p[0] = 0.0;
        chain.slots[0].mix = 1.0;
        let (l, r) = chain.tick_stereo(0.8, 48000.0);
        assert!(l > r, "balance 0 should be left-heavy, got L={l} R={r}");
    }

    #[test]
    fn contract_eq_bands_differ() {
        fn energy(id: fx::FxId, hz: f32) -> f32 {
            let mut chain = fx::FxChain::new(48000.0);
            let mut slot = fx::FxSlot::new(id);
            slot.p = [1.0, 0.0, 1.0, 0.5];
            slot.mix = 1.0;
            chain.slots.push(slot);
            let mut acc = 0.0f32;
            for n in 0..2048 {
                let x = (n as f32 * hz / 48000.0 * std::f32::consts::TAU).sin();
                let y = chain.tick(x, 48000.0);
                acc += y * y;
            }
            acc
        }
        let e3 = energy(fx::FxId::Eq3, 2000.0);
        let e5 = energy(fx::FxId::Eq5, 2000.0);
        let e8 = energy(fx::FxId::Eq8, 2000.0);
        assert!(
            (e3 - e5).abs() > 1.0 && (e5 - e8).abs() > 1.0,
            "EQ3/5/8 must differ at 2kHz: {e3} {e5} {e8}"
        );
    }

    #[test]
    fn contract_arp_steps_chord() {
        let mut rt = engine();
        rt.tracks[2].fx.slots.push(fx::FxSlot::new(fx::FxId::Arp));
        rt.apply(Command::LaunchClip { track: 2, scene: 0 });
        let mut seen = std::collections::BTreeSet::new();
        let sixteenth = (rt.sr as f64 * 60.0 / rt.bpm as f64 / 4.0) as usize;
        for _ in 0..6 {
            let mut buf = vec![0.0f32; sixteenth.max(64) * 2];
            rt.process(&mut buf);
            if let Some(n) = rt.tracks[2].arp_note {
                seen.insert(n);
            }
        }
        assert!(
            seen.len() >= 2,
            "arp should step overlapping chord notes, got {seen:?}"
        );
    }

    /// C7: builtin crate reloads a stem onto a deck, including when already loaded.
    #[test]
    fn contract_builtin_reload() {
        let mut rt = engine();
        rt.apply(Command::DeckUnload { deck: 0 });
        assert!(rt.decks[0].audio.is_none());
        rt.apply(Command::LoadBuiltin { deck: 0, stem: 0 });
        assert!(rt.decks[0].audio.is_some());
        assert!(rt.decks[0].title.contains("Drums"));
        rt.decks[0].pos = 9999.0;
        rt.apply(Command::LoadBuiltin { deck: 0, stem: 0 });
        assert!(rt.decks[0].pos < 1.0, "reload must re-seek the stem");
        rt.apply(Command::LoadBuiltin { deck: 1, stem: 1 });
        assert!(rt.decks[1].title.contains("Harmony"));
    }

    #[test]
    fn out_of_bounds_scene_commands_do_not_panic_or_clobber_playing() {
        let mut rt = engine();
        rt.apply(Command::LaunchScene { scene: 0 });
        assert_eq!(rt.tracks[0].playing.map(|p| p.scene), Some(0));

        for bad in [SCENES as u8, 9, u8::MAX] {
            rt.apply(Command::LaunchScene { scene: bad });
            rt.apply(Command::AddScene { scene: bad });
            rt.apply(Command::ToggleScene { scene: bad });
            rt.apply(Command::RestartScene { scene: bad });
            rt.apply(Command::FireClip {
                track: 0,
                scene: bad,
                looping: true,
            });
            rt.apply(Command::LaunchClip {
                track: 0,
                scene: bad,
            });
        }
        rt.apply(Command::FireClip {
            track: TRACKS as u8,
            scene: 0,
            looping: true,
        });
        assert_eq!(
            rt.tracks[0].playing.map(|p| p.scene),
            Some(0),
            "invalid scene/track commands must preserve active clips"
        );
    }

    #[test]
    fn deck_sync_targets_other_decks_pitched_bpm_or_session_bpm() {
        let mut rt = engine();
        rt.decks[0].pitch_range = 2;
        rt.decks[0].pitch = 0.75;
        let expected = rt.decks[0].audio.as_ref().unwrap().bpm * rt.decks[0].pitch_rate();
        rt.apply(Command::DeckSync { deck: 1 });
        assert!(rt.decks[1].sync);
        assert!(
            (rt.decks[1].sync_bpm - expected).abs() < 0.1,
            "sync_bpm={} expected={expected}",
            rt.decks[1].sync_bpm
        );

        rt.apply(Command::DeckUnload { deck: 0 });
        rt.bpm = 132.0;
        rt.apply(Command::DeckSync { deck: 1 });
        assert!(!rt.decks[1].sync);
        rt.apply(Command::DeckSync { deck: 1 });
        assert!((rt.decks[1].sync_bpm - 132.0).abs() < 0.1);
    }

    #[test]
    fn silent_mode_engine_drains_commands_and_advances_when_playing() {
        let eng = Engine::start_silent_for_test();
        assert!(!eng.audio_active());
        assert_eq!(eng.sr(), 48000);
        eng.cmd.send(Command::SetBpm(136.0)).unwrap();
        let deadline = Instant::now() + Duration::from_secs(1);
        while (eng.snapshot().bpm - 136.0).abs() >= 0.01 {
            assert!(Instant::now() < deadline, "timed out waiting for SetBpm");
            std::thread::sleep(Duration::from_millis(10));
        }

        eng.cmd.send(Command::TogglePlay).unwrap();
        let deadline = Instant::now() + Duration::from_secs(1);
        loop {
            let snap = eng.snapshot();
            if snap.playing && snap.beat > 0.0 {
                break;
            }
            assert!(
                Instant::now() < deadline,
                "timed out waiting for silent mode beat advance"
            );
            std::thread::sleep(Duration::from_millis(10));
        }
        drop(eng);
    }

    #[test]
    fn dispatch_rt_command_drains_queued_commands_in_fifo_order() {
        let (tx, rx) = crossbeam_channel::bounded(8);
        let snap = Arc::new(Mutex::new(Snapshot::default()));
        let rt = Mutex::new(RtEngine::new(48000.0, rx, snap));
        // Enqueue an earlier command via channel, then send a later command directly.
        tx.send(Command::SetBpm(110.0)).unwrap();
        dispatch_rt_command(&rt, &tx, Command::NudgeBpm(5.0), None).unwrap();
        assert!(
            (rt.lock().bpm - 115.0).abs() < 0.01,
            "expected queued SetBpm(110) before NudgeBpm(+5)"
        );
    }

    #[test]
    fn engine_ignores_non_finite_parameters_and_bad_sample_rates() {
        let (_tx, rx) = crossbeam_channel::bounded(8);
        let mut rt = RtEngine::new(0.0, rx, Arc::new(Mutex::new(Snapshot::default())));
        assert_eq!(rt.sr, 48_000.0);
        rt.set_sample_rate(0);
        assert_eq!(rt.sr, 48_000.0);
        rt.set_sample_rate(1_000_000);
        assert_eq!(rt.sr, 384_000.0);
        rt.set_sample_rate(48_000);

        let orig_bpm = rt.bpm;
        let orig_master = rt.master;
        let orig_xfader = rt.xfader;
        for cmd in [
            Command::SetBpm(f32::NAN),
            Command::SetBpm(f32::INFINITY),
            Command::NudgeBpm(f32::NAN),
            Command::Xfader(f32::NAN),
            Command::Master(f32::INFINITY),
            Command::CueMix(f32::NAN),
            Command::Quant(f32::NAN),
            Command::DeckPitch {
                deck: 0,
                value: f32::NAN,
            },
            Command::DeckGain {
                deck: 0,
                value: f32::NAN,
            },
            Command::DeckEq {
                deck: 0,
                band: 0,
                value: f32::NAN,
            },
            Command::DeckEq {
                deck: 0,
                band: 3,
                value: 0.2,
            },
            Command::DeckEq {
                deck: 0,
                band: 200,
                value: 0.2,
            },
            Command::DeckFilter {
                deck: 0,
                value: f32::NAN,
            },
            Command::DeckJog {
                deck: 0,
                delta: f32::NAN,
            },
            Command::DeckSeek {
                deck: 0,
                frac: f32::NAN,
            },
            Command::DeckLoop {
                deck: 0,
                beats: f32::NAN,
            },
            Command::DeckLoop {
                deck: 0,
                beats: -4.0,
            },
            Command::TrackGain {
                track: 0,
                value: f32::NAN,
            },
            Command::TrackPan {
                track: 0,
                value: f32::NAN,
            },
            Command::FxWet {
                slot: 0,
                value: f32::NAN,
            },
        ] {
            rt.apply(cmd);
        }
        assert_eq!(rt.bpm, orig_bpm);
        assert_eq!(rt.master, orig_master);
        assert_eq!(rt.xfader, orig_xfader);
        assert!(eq_gain(-1.0).is_finite());
        assert!(eq_gain(f32::NAN).is_finite());

        rt.apply(Command::LaunchScene { scene: 0 });
        rt.apply(Command::DeckPlay { deck: 0 });
        let mut buf = vec![0.0f32; 512];
        rt.process(&mut buf);
        assert!(buf.iter().all(|s| s.is_finite()));
    }

    #[test]
    fn engine_tap_octave_bounds_and_interleaved_channel_edge_cases() {
        let mut rt = engine();

        // Out-of-order Tap instants must not panic and valid monotonic taps update BPM
        let t1 = Instant::now();
        let t0 = t1.checked_sub(Duration::from_millis(500)).unwrap_or(t1);
        let t2 = t1 + Duration::from_millis(500);
        rt.apply(Command::Tap(t1));
        rt.apply(Command::Tap(t0));
        rt.apply(Command::Tap(t2));
        assert!(rt.bpm.is_finite() && (40.0..=240.0).contains(&rt.bpm));

        // Extreme SamplerOct deltas must saturate without i8 overflow; sampler_pitch stays 0..=127
        rt.apply(Command::SamplerOct(i8::MAX));
        assert_eq!(rt.sampler_oct, 7);
        rt.apply(Command::SamplerOct(i8::MIN));
        assert_eq!(rt.sampler_oct, 1);
        assert!(sampler_pitch(-1, 127, 255) <= 127);
        assert!(sampler_pitch(-1, -128, 0) <= 127);

        // Out-of-range OpenFxTrack / OpenFxScene and DeckEqSolo / DeckLoopDouble safety
        rt.apply(Command::OpenFxTrack(100));
        assert_eq!(rt.fx_view, -1);
        rt.apply(Command::OpenFxScene(100));
        assert_eq!(rt.fx_view, -1);
        rt.apply(Command::DeckEqSolo { deck: 0, band: 255 });
        assert!((0..4).contains(&rt.decks[0].eq_solo));
        rt.apply(Command::DeckLoop {
            deck: 0,
            beats: 4.0,
        });
        for _ in 0..80 {
            rt.apply(Command::DeckLoopDouble { deck: 0 });
        }
        assert!(rt.decks[0].loop_len.is_finite());

        // process_interleaved across ch=0, ch=1 (mono), ch=4 (surround zeroes channels 2..4), and empty slice
        let mut empty = [];
        rt.process_interleaved(&mut empty, 0);
        let mut mono = vec![0.0f32; 64];
        rt.process_interleaved(&mut mono, 1);
        assert!(mono.iter().all(|s| s.is_finite()));
        let mut quad = vec![1.0f32; 64];
        rt.process_interleaved(&mut quad, 4);
        assert!(quad.iter().all(|s| s.is_finite()));
        for frame in quad.as_chunks::<4>().0 {
            assert_eq!(frame[2], 0.0);
            assert_eq!(frame[3], 0.0);
        }
    }

    #[test]
    fn bounded_cache_evicts_lru_and_converges_under_concurrent_misses() {
        let cache = Arc::new(BoundedCache::<u32, Arc<u32>>::new(3));
        let v1 = cache.get_or_insert_with(1, true, || Arc::new(10));
        let v2 = cache.get_or_insert_with(2, true, || Arc::new(20));
        let _v3 = cache.get_or_insert_with(3, true, || Arc::new(30));
        assert_eq!(cache.len(), 3);

        // Touch key 1 so key 2 becomes LRU; inserting key 4 must evict key 2, keeping key 1.
        let v1_hit = cache.get_or_insert_with(1, true, || panic!("expected cache hit for key 1"));
        assert!(Arc::ptr_eq(&v1, &v1_hit));
        let _v4 = cache.get_or_insert_with(4, true, || Arc::new(40));
        assert_eq!(cache.len(), 3);
        let v1_still =
            cache.get_or_insert_with(1, true, || panic!("key 1 should survive LRU eviction"));
        assert!(Arc::ptr_eq(&v1, &v1_still));
        let v2_rebuilt = cache.get_or_insert_with(2, true, || Arc::new(20));
        assert!(!Arc::ptr_eq(&v2, &v2_rebuilt));

        // Uncacheable lookup must never alias an already-cached key or mutate capacity.
        let uncached = cache.get_or_insert_with(1, false, || Arc::new(99));
        assert_eq!(*uncached, 99);
        assert!(!Arc::ptr_eq(&v1, &uncached));
        assert_eq!(cache.len(), 3);

        // Concurrent cache misses on the same key must converge on a single Arc instance.
        let barrier = Arc::new(std::sync::Barrier::new(4));
        let mut handles = Vec::new();
        for _ in 0..4 {
            let c = Arc::clone(&cache);
            let b = Arc::clone(&barrier);
            handles.push(std::thread::spawn(move || {
                c.get_or_insert_with(42, true, || {
                    b.wait();
                    Arc::new(420)
                })
            }));
        }
        let results: Vec<Arc<u32>> = handles.into_iter().map(|h| h.join().unwrap()).collect();
        for other in &results[1..] {
            assert!(
                Arc::ptr_eq(&results[0], other),
                "concurrent cache misses must converge on one Arc"
            );
        }
    }

    #[test]
    fn builtin_caches_reuse_immutable_arcs_and_guard_degenerate_inputs() {
        // Use <= 2 fresh valid low-sr keys so global caches stay well below MAX_BUILTIN_CACHE_ENTRIES.
        let (a1, b1) = demo_stems(16_000, 124.0);
        let (a2, b2) = demo_stems(16_000, 124.0);
        assert!(Arc::ptr_eq(&a1, &a2) && Arc::ptr_eq(&b1, &b2));
        assert_eq!(a1.sr, 16_000);
        assert_eq!(a1.bpm, 124.0);

        let (a_other, _) = demo_stems(16_000, 128.0);
        assert!(!Arc::ptr_eq(&a1, &a_other));
        assert_eq!(a_other.bpm, 128.0);

        let k1 = build_kit(16_000);
        let k2 = build_kit(16_000);
        assert!(Arc::ptr_eq(&k1[0], &k2[0]));
        assert_eq!(k1[0].sr, 16_000);

        let p1 = build_pad_banks(16_000);
        let p2 = build_pad_banks(16_000);
        assert!(Arc::ptr_eq(&p1[0][0], &p2[0][0]));
        assert_eq!(p1[0][0].sr, 16_000);

        // Degenerate sample rates & BPMs must stay finite, avoid OOM, and never enter/alias cache.
        let (z_a, z_b) = demo_stems(0, 124.0);
        assert_eq!(z_a.sr, 0);
        assert!(z_a.data.is_empty() && z_b.data.is_empty());
        assert!(build_kit(0).iter().all(|s| s.data.is_empty() && s.sr == 0));
        assert!(build_pad_banks(0)
            .iter()
            .flatten()
            .all(|s| s.data.is_empty() && s.sr == 0));

        let valid_max_kit = build_kit(384_000);
        let over_kit_1 = build_kit(u32::MAX);
        let over_kit_2 = build_kit(u32::MAX);
        assert_eq!(over_kit_1[0].sr, 384_000);
        assert!(!Arc::ptr_eq(&over_kit_1[0], &valid_max_kit[0]));
        assert!(!Arc::ptr_eq(&over_kit_1[0], &over_kit_2[0]));

        let over_pads_1 = build_pad_banks(u32::MAX);
        let over_pads_2 = build_pad_banks(u32::MAX);
        assert_eq!(over_pads_1[0][0].sr, 384_000);
        assert!(!Arc::ptr_eq(&over_pads_1[0][0], &over_pads_2[0][0]));

        for bad_bpm in [
            f32::NAN,
            f32::INFINITY,
            f32::NEG_INFINITY,
            0.0,
            -0.0,
            0.5,
            300.0,
        ] {
            let (s1, h1) = demo_stems(8_000, bad_bpm);
            let (s2, _) = demo_stems(8_000, bad_bpm);
            assert!(
                !Arc::ptr_eq(&s1, &s2),
                "degenerate bpm {bad_bpm} was cached"
            );
            assert!(s1.bpm.is_finite() && (40.0..=240.0).contains(&s1.bpm));
            assert!(s1.data.iter().all(|v| v.is_finite()));
            assert!(h1.data.iter().all(|v| v.is_finite()));
        }
    }

    #[test]
    fn zero_clone_audio_thread_arp_and_drum_parity() {
        fn render_session() -> (Vec<f32>, Vec<u8>) {
            let mut rt = engine();
            // Exercise Arp with duplicate pitches, >127 pitch, and non-finite note timing.
            rt.tracks[2].fx.slots.push(fx::FxSlot::new(fx::FxId::Arp));
            rt.tracks[2].clips[0].notes = vec![
                MidiNote {
                    pitch: 200,
                    start: 0.0,
                    len: 4.0,
                    vel: 100,
                },
                MidiNote {
                    pitch: 60,
                    start: 0.0,
                    len: 4.0,
                    vel: 100,
                },
                MidiNote {
                    pitch: 60,
                    start: 0.0,
                    len: 4.0,
                    vel: 100,
                },
                MidiNote {
                    pitch: 67,
                    start: 0.0,
                    len: 4.0,
                    vel: 100,
                },
                MidiNote {
                    pitch: 72,
                    start: f32::NAN,
                    len: 1.0,
                    vel: 100,
                },
            ];
            rt.apply(Command::LaunchScene { scene: 0 });
            rt.playing = true;
            let sixteenth = (rt.sr as f64 * 60.0 / rt.bpm as f64 / 4.0) as usize;
            let mut out = Vec::new();
            let mut arp_seq = Vec::new();
            for _ in 0..4 {
                let mut block = vec![0.0f32; sixteenth.max(64) * 2];
                rt.process(&mut block);
                out.extend_from_slice(&block);
                if let Some(n) = rt.tracks[2].arp_note {
                    arp_seq.push(n);
                }
            }
            // Verify set_sample_rate + LoadBuiltin keeps rendering finite audio cleanly.
            rt.set_sample_rate(44_100);
            rt.apply(Command::LoadBuiltin { deck: 0, stem: 0 });
            rt.apply(Command::DeckPlay { deck: 0 });
            let mut tail = vec![0.0f32; 1024];
            rt.process(&mut tail);
            assert!(tail.iter().all(|s| s.is_finite()));
            out.extend_from_slice(&tail);
            (out, arp_seq)
        }

        let (buf1, seq1) = render_session();
        let (buf2, seq2) = render_session();
        assert_eq!(buf1, buf2, "repeated sessions must render identical audio");
        assert_eq!(seq1, seq2);
        assert!(buf1.iter().all(|s| s.is_finite()));
        assert!(
            seq1.contains(&60) && seq1.contains(&67) && seq1.contains(&200),
            "arp bitset must step deduplicated sorted pitches including >127: {seq1:?}"
        );
    }
}
