const PACKETS_PER_SECOND: usize = 100;
const WINDOWS_AFTER_GAP: usize = 2;
const START_PACKETS: usize = 2;

pub(super) struct PlaybackBacklog {
    window: usize,
    threshold: usize,
    reserve: usize,
    remaining: usize,
    min_spare: usize,
}

impl PlaybackBacklog {
    pub(super) fn new(hz: u32) -> Self {
        const BUDGET_MS: u64 = 100;
        const RESERVE_MS: u64 = 40;
        let frames = |ms| (u64::from(hz) * ms / super::MILLISECONDS_PER_SECOND as u64) as usize;
        Self {
            window: hz as usize,
            threshold: frames(BUDGET_MS) + hz as usize / PACKETS_PER_SECOND,
            reserve: frames(RESERVE_MS),
            remaining: hz as usize,
            min_spare: usize::MAX,
        }
    }

    pub(super) fn discard_frames(&mut self, queued: usize, needed: usize) -> usize {
        let spare = queued.saturating_sub(needed);
        let packet = self.window / PACKETS_PER_SECOND;
        let budget = self.threshold - packet;
        let refill = queued > self.min_spare && spare >= self.threshold;
        let (mut next, gap) = self.advance(queued, needed, refill);
        let observed = self.window.saturating_sub(self.remaining);
        let warmup = START_PACKETS * packet;
        let starting = self.min_spare == usize::MAX || observed < warmup + needed;
        if gap || (spare < self.threshold && starting) {
            // A healthy stream can straddle packet boundaries before a stall.
            let paced = queued <= packet || (observed > 0 && spare < packet);
            let credit = if paced { warmup } else { 0 };
            self.remaining = next.max(self.window - credit);
            self.min_spare = usize::MAX;
            return 0;
        }

        let large = self.threshold + self.reserve;
        let extra = spare.saturating_sub(self.min_spare);
        if (next..self.remaining).contains(&self.window) && spare > large {
            self.remaining = next.saturating_sub(extra.saturating_sub(packet).min(large));
            self.min_spare = spare;
            return 0;
        }
        // A draining packet group can look like repeated small refills.
        if spare < self.threshold && queued > self.min_spare && self.min_spare > budget {
            let deficit = (self.threshold - spare) as u64 * needed as u64;
            next = self.remaining + deficit.div_ceil(self.threshold as u64) as usize;
        } else if self.min_spare == budget && self.remaining <= warmup {
            // One early packet must not finish the observation on a steady queue.
            let growth = extra.min(queued.saturating_sub(self.threshold));
            next = self.remaining.saturating_sub(needed.min(growth));
        }
        self.min_spare = self.min_spare.min(spare);
        if next > 0 || !refill {
            self.remaining = next;
            return 0;
        }
        self.remaining = self.window + packet - extra.min(large).saturating_sub(budget);
        std::mem::replace(&mut self.min_spare, usize::MAX) - self.reserve
    }

    // A single batch can feed several callbacks. Only a refill starts the final window.
    fn advance(&self, queued: usize, needed: usize, refill: bool) -> (usize, bool) {
        let spare = queued.saturating_sub(needed);
        let span = WINDOWS_AFTER_GAP * self.window;
        let grace = span.saturating_sub(self.reserve.max(needed));
        let before = self.remaining;
        let mut next = before.saturating_sub(needed);
        if before > span && queued > 0 {
            let budget = self.threshold - self.window / PACKETS_PER_SECOND;
            let near_budget = spare > budget && spare < budget + self.reserve;
            next = grace.saturating_sub(needed + if near_budget { 0 } else { before - span });
        }
        // A short interruption can follow sound already played since the stall.
        if queued < needed && next <= self.window {
            return (span + self.threshold + self.reserve, true);
        }
        if !refill && (next..before).contains(&self.window) {
            next = before;
        }
        let gap = queued < needed || (self.min_spare != usize::MAX && spare <= self.reserve);
        if gap && (before <= self.window || before >= grace) {
            next = next.max(grace + spare);
        }
        (next, gap)
    }
}
