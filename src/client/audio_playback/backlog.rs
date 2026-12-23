const PACKETS_PER_SECOND: usize = 100;
const WINDOWS_AFTER_GAP: usize = 2;
const START_PACKETS: usize = 2;

pub(super) struct PlaybackBacklog {
    window_frames: usize,
    threshold_frames: usize,
    reserve_frames: usize,
    remaining_frames: usize,
    min_spare: usize,
}

impl PlaybackBacklog {
    pub(super) fn new(hz: u32) -> Self {
        const LAG_BUDGET_MS: u64 = 100;
        const RESERVE_MS: u64 = 40;
        let frames = |ms| (u64::from(hz) * ms / super::MILLISECONDS_PER_SECOND as u64) as usize;
        Self {
            window_frames: hz as usize,
            threshold_frames: frames(LAG_BUDGET_MS) + hz as usize / PACKETS_PER_SECOND,
            reserve_frames: frames(RESERVE_MS),
            remaining_frames: hz as usize,
            min_spare: usize::MAX,
        }
    }

    // After an underrun, wait for a refill. A single batch can cover several callbacks.
    pub(super) fn discard_frames(&mut self, queued: usize, needed: usize) -> usize {
        let packet = self.window_frames / PACKETS_PER_SECOND;
        let budget = self.threshold_frames - packet;
        let spare = queued.saturating_sub(needed);
        let before = self.remaining_frames;
        let mut remaining = before.saturating_sub(needed);
        let span = WINDOWS_AFTER_GAP * self.window_frames;
        let large = self.threshold_frames + self.reserve_frames;
        let grace = span.saturating_sub(self.reserve_frames.max(needed));
        if before > span && queued > 0 {
            let near_budget = spare > budget && spare < large - packet;
            remaining = grace.saturating_sub(needed + if near_budget { 0 } else { before - span });
        }
        let entering = (remaining..before).contains(&self.window_frames);
        let refill = queued > self.min_spare && spare >= self.threshold_frames;
        if entering && !refill {
            remaining = before;
        }
        let gap = queued < needed || (self.min_spare != usize::MAX && spare <= self.reserve_frames);
        let observed = self.window_frames.saturating_sub(before);
        if gap || (spare < self.threshold_frames && observed < START_PACKETS * packet + needed) {
            if queued < needed && (before <= self.window_frames || entering) {
                // Time the underrun. A quick refill can follow audio already heard after a pause.
                remaining = span + large;
            } else if gap && (before <= self.window_frames || before >= grace) {
                remaining = remaining.max(grace + spare);
            }
            self.remaining_frames = remaining.max(self.window_frames);
            self.min_spare = usize::MAX;
            return 0;
        }
        let extra = spare.saturating_sub(self.min_spare);
        if entering && refill && spare > large {
            let credit = extra.saturating_sub(packet).min(large);
            self.remaining_frames = remaining.saturating_sub(credit);
            self.min_spare = spare;
            return 0;
        }
        // Below budget, a draining queue can look like repeated small refills.
        if spare < self.threshold_frames && queued > self.min_spare && self.min_spare > budget {
            let deficit = (self.threshold_frames - spare) as u64 * needed as u64;
            remaining = before + deficit.div_ceil(self.threshold_frames as u64) as usize;
        }
        if remaining > 0 || !refill {
            self.remaining_frames = remaining;
            self.min_spare = self.min_spare.min(spare);
            return 0;
        }
        self.finish_window(spare, extra.min(large).saturating_sub(budget))
    }

    fn finish_window(&mut self, spare: usize, credit: usize) -> usize {
        // Allow one packet to confirm a new backlog after a small correction.
        let packet = self.window_frames / PACKETS_PER_SECOND;
        self.remaining_frames = self.window_frames + packet - credit;
        std::mem::replace(&mut self.min_spare, usize::MAX).min(spare) - self.reserve_frames
    }
}
