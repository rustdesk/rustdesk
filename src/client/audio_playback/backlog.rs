const PACKETS_PER_SECOND: usize = 100;
const BUDGET_MS: u64 = 100;
const RESERVE_MS: u64 = 40;
const RECOVERY_SECS: usize = 2;

#[derive(Default)]
pub(super) struct PlaybackBacklog {
    rate: usize,
    previous_spare: usize,
    min_spare: usize,
    observed: usize,
    gap_wait: Option<usize>,
}

impl PlaybackBacklog {
    pub(super) fn new(hz: u32) -> Self {
        Self {
            rate: hz as usize,
            ..Self::default()
        }
    }

    pub(super) fn discard_frames(&mut self, queued: usize, needed: usize) -> usize {
        let packet = self.rate / PACKETS_PER_SECOND;
        let budget = self.frames(BUDGET_MS);
        let reserve = self.frames(RESERVE_MS);
        let spare = queued.saturating_sub(needed);
        self.track_gap(queued, needed, reserve);
        let previous = std::mem::replace(&mut self.previous_spare, spare);
        let refill = queued > previous;
        let threshold = budget + packet;
        let over_budget = spare >= threshold;
        self.observe(spare, needed, refill && !over_budget);
        // One capture block can span several callbacks. Don't count its tail as sustained backlog.
        if self.min_spare < threshold && spare - self.min_spare >= budget {
            self.observed = 0;
        }
        if self.observed < self.rate || !refill || !over_budget || previous < budget {
            return 0;
        }
        let mut discard = self.min_spare - reserve;
        if let Some(wait) = self.gap_wait {
            // Leave room for one packet inside the budget after an underrun.
            discard = discard.min(spare - budget + packet);
            // Count skipped frames toward recovery only in the last 100 ms.
            if wait >= discard.min(budget) || previous < budget + packet.max(needed) {
                return 0;
            }
        }
        self.gap_wait = None;
        self.observed = 0;
        self.previous_spare -= discard;
        discard
    }

    fn observe(&mut self, spare: usize, needed: usize, low_refill: bool) {
        // Measure the minimum in the latter half so split deliveries can settle.
        self.min_spare = if self.observed < self.rate / 2 {
            spare
        } else {
            self.min_spare.min(spare)
        };
        if spare <= self.frames(RESERVE_MS) || (low_refill && self.gap_wait.is_some()) {
            self.observed = 0;
        } else if low_refill {
            self.observed = self.observed.saturating_sub(self.rate / PACKETS_PER_SECOND);
        } else {
            self.observed = (self.observed + needed).min(self.rate);
        }
    }

    fn track_gap(&mut self, queued: usize, needed: usize, reserve: usize) {
        // A short second interruption can be part of the same restart.
        let dry = queued < needed && self.gap_wait.unwrap_or_default() <= self.rate + reserve;
        let low = queued <= needed + reserve;
        let drained = self.observed == self.rate && low;
        if dry || drained {
            self.gap_wait = Some(RECOVERY_SECS * self.rate);
        } else if self.gap_wait == Some(0) && low && queued > self.previous_spare {
            self.gap_wait = None;
        }
        if let Some(wait) = &mut self.gap_wait {
            *wait = wait.saturating_sub(queued.min(needed));
        }
    }

    fn frames(&self, ms: u64) -> usize {
        (self.rate as u64 * ms / super::MILLISECONDS_PER_SECOND as u64) as usize
    }
}
