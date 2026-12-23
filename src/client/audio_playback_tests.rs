use super::{super::AudioBuffer, AudioPlaybackConfig, AudioPlaybackRecovery, AudioPlaybackWriter};
use ringbuf::{ring_buffer::RbBase, Rb};
use std::{
    sync::{atomic::Ordering, mpsc, Arc, Mutex},
    time::Duration,
};

const SAMPLE_RATE: u32 = 48_000;
const CHANNELS: usize = 2;
const ACTIVE_FRAME: [f32; CHANNELS] = [0.8, -0.8];
const OPPOSITE_ACTIVE_FRAME: [f32; CHANNELS] = [-0.8, 0.8];
const ACTIVE_FRAMES: usize = 300;
const SILENT_FRAMES: usize = 300;
const TRANSITION_FRAMES: usize =
    SAMPLE_RATE as usize * super::UNDERRUN_DECLICK_MS / super::MILLISECONDS_PER_SECOND;
const MAX_SAMPLE_STEP: f32 = 0.01;
const BLOCK_MS: usize = 10;
const BLOCK_FRAMES: usize = SAMPLE_RATE as usize * BLOCK_MS / super::MILLISECONDS_PER_SECOND;
const RESUMED_MS: usize = 2_000;
const RECENT_MS: usize = 100;
const FIRST_BURST: usize = 20 / BLOCK_MS;

fn playback() -> (AudioBuffer, AudioPlaybackWriter) {
    let config = AudioPlaybackConfig {
        sample_rate: SAMPLE_RATE,
        channels: CHANNELS,
    };
    let pcm = AudioBuffer::default();
    let writer = AudioPlaybackWriter::new(config, pcm.0.clone(), pcm.1.clone()).unwrap();
    (pcm, writer)
}

#[test]
fn playback_catches_up_after_a_stall_without_muting() {
    const STALL_MS: usize = 300;
    let (pcm, mut writer) = playback();
    let old = ACTIVE_FRAME.repeat(BLOCK_FRAMES);
    let recent = OPPOSITE_ACTIVE_FRAME.repeat(BLOCK_FRAMES);
    let mut output = vec![0.0_f32; old.len()];
    pcm.append_pcm(&old);
    writer.write_output(&mut output);
    for _ in 0..STALL_MS / BLOCK_MS {
        pcm.append_pcm(&old);
    }
    for elapsed in (0..RESUMED_MS).step_by(BLOCK_MS) {
        pcm.append_pcm(if elapsed < RESUMED_MS - RECENT_MS {
            &old
        } else {
            &recent
        });
        writer.write_output(&mut output);
        if elapsed < RESUMED_MS - RECENT_MS {
            assert!(output
                .iter()
                .zip(&old)
                .all(|(actual, expected)| (actual - expected).abs() <= f32::EPSILON));
        }
    }
    assert_eq!(&output[output.len() - CHANNELS..], &OPPOSITE_ACTIVE_FRAME);
}

#[test]
fn playback_catches_up_when_delivery_resumes_in_stages() {
    check_staged_restart((120, 120), 20, BLOCK_MS);
    check_staged_restart((300, 300), 20, 30);
    check_staged_restart((300, 300), 90, 100);
    check_staged_restart((300, 0), 40, BLOCK_MS);
    check_callback_resize_during_restart();
}

fn check_callback_resize_during_restart() {
    const INITIAL_MS: usize = 960;
    const LARGE_FRAMES: usize = 3_072;
    const SMALL_FRAMES: usize = 64;
    const BACKLOG: usize = 300 / BLOCK_MS;
    let (pcm, mut writer) = playback();
    let block = ACTIVE_FRAME.repeat(BLOCK_FRAMES);
    let mut output = vec![0.0_f32; block.len()];
    writer.write_output(&mut output);
    for _ in 0..INITIAL_MS / BLOCK_MS {
        pcm.append_pcm(&block);
        writer.write_output(&mut output);
    }
    writer.write_output(&mut vec![0.0_f32; LARGE_FRAMES * CHANNELS]);
    pcm.append_pcm(&block.repeat(FIRST_BURST));
    writer.write_output(&mut [0.0_f32; SMALL_FRAMES * CHANNELS]);
    pcm.append_pcm(&block.repeat(BACKLOG));
    for _ in 0..RESUMED_MS / BLOCK_MS {
        pcm.append_pcm(&block);
        writer.write_output(&mut output);
        assert_eq!(&output[output.len() - CHANNELS..], &ACTIVE_FRAME);
    }
}

fn check_staged_restart((stall_ms, dry_ms): (usize, usize), first_ms: usize, callback_ms: usize) {
    let (pcm, mut writer) = playback();
    let old = ACTIVE_FRAME.repeat(BLOCK_FRAMES);
    let recent = OPPOSITE_ACTIVE_FRAME.repeat(BLOCK_FRAMES);
    let mut output = vec![0.0_f32; old.len()];
    for _ in 0..dry_ms / BLOCK_MS {
        writer.write_output(&mut output);
    }
    pcm.append_pcm(&old.repeat(first_ms / BLOCK_MS));
    let mut initial = vec![0.0; old.len() * callback_ms / BLOCK_MS];
    for _ in 0..(first_ms + BLOCK_MS) / callback_ms {
        writer.write_output(&mut initial);
    }
    pcm.append_pcm(&old.repeat(stall_ms / BLOCK_MS + 1));
    for elapsed in (first_ms + BLOCK_MS..RESUMED_MS).step_by(BLOCK_MS) {
        pcm.append_pcm(if elapsed < RESUMED_MS - RECENT_MS {
            &old
        } else {
            &recent
        });
        writer.write_output(&mut output);
    }
    assert_eq!(&output[output.len() - CHANNELS..], &OPPOSITE_ACTIVE_FRAME);
}

#[test]
fn playback_stays_continuous_when_packets_arrive_late_again() {
    check_repeated_delay(100, 3_000, &[]);
    check_repeated_delay(120, 2_000, &[]);
    check_repeated_delay(120, 2_030, &[]);
    check_repeated_delay(300, 2_000, &[]);
    check_repeated_delay(300, 2_200, &[]);
    check_repeated_delay(100, 3_000, &[(1_500, 1)]);
    check_repeated_delay(100, 3_000, &[(1_500, 3), (2_500, 1)]);
    for n in [3, 4] {
        let early = (110..3_100).step_by(n * BLOCK_MS).map(|ms| (ms, n - 1));
        check_repeated_delay(100, 3_100, &early.collect::<Vec<_>>());
    }
}

fn check_repeated_delay(delay_ms: usize, period_ms: usize, early_batches: &[(usize, usize)]) {
    let (pcm, mut writer) = playback();
    let block = ACTIVE_FRAME.repeat(BLOCK_FRAMES);
    let mut output = vec![0.0_f32; block.len()];
    pcm.append_pcm(&block);
    writer.write_output(&mut output);
    let mut sent = 0;
    for due in 1..=period_ms / BLOCK_MS {
        let early = early_batches.iter().find(|(ms, _)| *ms == due * BLOCK_MS);
        while due * BLOCK_MS > delay_ms && sent < due + early.map_or(0, |(_, count)| *count) {
            pcm.append_pcm(&block);
            sent += 1;
        }
        writer.write_output(&mut output);
    }
    assert_eq!(sent * BLOCK_MS, period_ms);
    for _ in 0..delay_ms / BLOCK_MS {
        writer.write_output(&mut output);
        assert_eq!(&output[output.len() - CHANNELS..], &ACTIVE_FRAME);
    }
}

#[test]
fn writing_audio_observes_discard_and_releases_buffer_lock() {
    const INPUT: [f32; 4] = [0.1, 0.2, 0.3, 0.4];
    const GENERATION: usize = 7;
    let buffer = Arc::new(Mutex::new(ringbuf::HeapRb::new(INPUT.len())));
    let generation = Arc::new(super::AtomicUsize::new(0));
    let config = AudioPlaybackConfig {
        sample_rate: SAMPLE_RATE,
        channels: CHANNELS,
    };
    let mut writer = AudioPlaybackWriter::new(config, buffer.clone(), generation.clone()).unwrap();
    {
        let mut buffer = buffer.lock().unwrap();
        buffer.push_slice(&INPUT);
        generation.store(GENERATION, Ordering::Relaxed);
    }
    let mut output = [0.0_f32; INPUT.len()];

    writer.write_output(&mut output);

    assert_eq!(writer.buffered_input, INPUT);
    assert_eq!(writer.observed_discontinuity_generation, GENERATION);
    assert_eq!(buffer.try_lock().unwrap().occupied_len(), 0);
}

fn maximum_sample_step(samples: &[f32]) -> f32 {
    samples
        .windows(CHANNELS + 1)
        .map(|window| (window[CHANNELS] - window[0]).abs())
        .fold(0.0, f32::max)
}

#[test]
fn smooths_underflow_and_explicit_audio_discontinuities() {
    for explicit_discontinuity in [false, true] {
        let config = AudioPlaybackConfig {
            sample_rate: SAMPLE_RATE,
            channels: CHANNELS,
        };
        let mut recovery = AudioPlaybackRecovery::new(config).unwrap();
        let mut output = Vec::new();
        for _ in 0..ACTIVE_FRAMES {
            output.extend_from_slice(recovery.process_frame(Some(&ACTIVE_FRAME)).unwrap());
        }
        let transition_end = TRANSITION_FRAMES * CHANNELS;
        assert_eq!(
            &output[transition_end - CHANNELS..transition_end],
            ACTIVE_FRAME.as_slice(),
            "explicit_discontinuity={explicit_discontinuity}"
        );
        let resumed_frame = if explicit_discontinuity {
            recovery.begin_discontinuity();
            &OPPOSITE_ACTIVE_FRAME
        } else {
            for _ in 0..SILENT_FRAMES {
                output.extend_from_slice(recovery.process_frame(None).unwrap());
            }
            &ACTIVE_FRAME
        };
        for _ in 0..ACTIVE_FRAMES {
            output.extend_from_slice(recovery.process_frame(Some(resumed_frame)).unwrap());
        }
        let maximum = maximum_sample_step(&output);
        assert!(
            maximum <= MAX_SAMPLE_STEP,
            "step {maximum} exceeded {MAX_SAMPLE_STEP}, explicit={explicit_discontinuity}"
        );
        assert_eq!(
            &output[output.len() - CHANNELS..],
            resumed_frame,
            "explicit_discontinuity={explicit_discontinuity}"
        );
    }
}

const CALLBACK_SAMPLES: usize = 64;
const CALLBACK_TIMEOUT: Duration = Duration::from_secs(2);
const DISCARD_GENERATION: usize = 1;

fn write_while_buffer_is_locked(
    mut writer: AudioPlaybackWriter,
    buffer: &Arc<Mutex<ringbuf::HeapRb<f32>>>,
    generation: &Arc<super::AtomicUsize>,
) -> (AudioPlaybackWriter, [f32; CALLBACK_SAMPLES]) {
    let mut guard = buffer.lock().unwrap();
    let queued = OPPOSITE_ACTIVE_FRAME.repeat(ACTIVE_FRAMES);
    guard.push_slice(&queued);
    generation.store(DISCARD_GENERATION, Ordering::Relaxed);
    let (completed_tx, completed_rx) = mpsc::channel();
    let callback = std::thread::spawn(move || {
        let mut output = [0.0; CALLBACK_SAMPLES];
        crate::audio_resampler::allocation_tests::assert_no_allocations(|| {
            writer.write_output(&mut output);
        });
        completed_tx.send((writer, output)).unwrap();
    });
    let completed = completed_rx.recv_timeout(CALLBACK_TIMEOUT);
    let retained = guard.occupied_len();
    drop(guard);
    callback.join().unwrap();
    let result = completed.expect("playback callback waited for the buffer owner");
    assert_eq!(retained, queued.len());
    result
}

#[test]
fn playback_contention_preserves_queued_audio_and_recovers_after_release() {
    let samples = ACTIVE_FRAMES * CHANNELS;
    let buffer = Arc::new(Mutex::new(ringbuf::HeapRb::new(samples)));
    let generation = Arc::new(super::AtomicUsize::new(0));
    let config = AudioPlaybackConfig {
        sample_rate: SAMPLE_RATE,
        channels: CHANNELS,
    };
    let mut writer = AudioPlaybackWriter::new(config, buffer.clone(), generation.clone()).unwrap();
    buffer
        .lock()
        .unwrap()
        .push_slice(&ACTIVE_FRAME.repeat(ACTIVE_FRAMES));
    let mut output = vec![0.0; samples];
    writer.write_output(&mut output);
    assert_eq!(&output[samples - CHANNELS..], &ACTIVE_FRAME);

    let (mut writer, gap) = write_while_buffer_is_locked(writer, &buffer, &generation);

    assert_eq!(writer.status.contentions.load(Ordering::Relaxed), 1);
    assert!(writer.status.ready.load(Ordering::Acquire));
    assert_eq!(writer.observed_discontinuity_generation, 0);
    assert!(maximum_sample_step(&gap) <= MAX_SAMPLE_STEP);
    assert!(gap[0] > 0.0 && gap[0] < ACTIVE_FRAME[0]);
    assert_eq!(gap[1], -gap[0]);
    assert!(gap[CALLBACK_SAMPLES - CHANNELS] > 0.0);
    writer.write_output(&mut output);
    let mut transition = gap[gap.len() - CHANNELS..].to_vec();
    transition.extend_from_slice(&output[..TRANSITION_FRAMES * CHANNELS]);
    assert!(maximum_sample_step(&transition) <= MAX_SAMPLE_STEP);
    assert_eq!(
        writer.buffered_input,
        OPPOSITE_ACTIVE_FRAME.repeat(ACTIVE_FRAMES)
    );
    assert_eq!(writer.observed_discontinuity_generation, DISCARD_GENERATION);
    assert_eq!(&output[samples - CHANNELS..], &OPPOSITE_ACTIVE_FRAME);
    assert_eq!(buffer.lock().unwrap().occupied_len(), 0);
}
