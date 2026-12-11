use std::collections::VecDeque;
use std::time::{Duration, Instant};

// These are 20 ms blocks on Android TV. Bound the backlog so a slow encoder
// recovers without continuing to play old sound.
const MAX_BLOCKS: usize = 12;
const MAX_BLOCK_AGE: Duration = Duration::from_millis(250);

#[derive(Default)]
pub(super) struct AudioFrameQueue {
    enabled: bool,
    blocks: VecDeque<(Instant, Vec<u8>)>,
}

impl AudioFrameQueue {
    pub(super) fn set_enable(&mut self, enabled: bool) {
        self.enabled = enabled;
        self.blocks.clear();
    }

    pub(super) fn push(&mut self, data: &[u8]) {
        if !self.enabled || data.is_empty() {
            return;
        }
        let mut buffer = if self.blocks.len() == MAX_BLOCKS {
            self.blocks
                .pop_front()
                .map(|(_, buffer)| buffer)
                .unwrap_or_default()
        } else {
            Vec::new()
        };
        buffer.clear();
        buffer.extend_from_slice(data);
        self.blocks.push_back((Instant::now(), buffer));
    }

    pub(super) fn take(&mut self, dst: &mut Vec<u8>) -> Option<()> {
        while let Some((arrived, buffer)) = self.blocks.pop_front() {
            if arrived.elapsed() <= MAX_BLOCK_AGE {
                *dst = buffer;
                return Some(());
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_every_block_in_order_and_clears_on_disable() {
        let mut queue = AudioFrameQueue::default();
        queue.set_enable(true);
        queue.push(&[11]);
        queue.push(&[22]);
        queue.push(&[33]);

        let mut block = Vec::new();
        for sample in [11, 22, 33] {
            assert_eq!(queue.take(&mut block), Some(()));
            assert_eq!(block, [sample]);
        }
        queue.push(&[44]);
        queue.set_enable(false);
        queue.push(&[55]);
        queue.set_enable(true);
        assert_eq!(queue.take(&mut block), None);
    }

    #[test]
    fn discards_oldest_block_when_full() {
        let mut queue = AudioFrameQueue::default();
        queue.set_enable(true);
        for sample in 0..=MAX_BLOCKS {
            queue.push(&[sample as u8]);
        }
        let mut block = Vec::new();
        for sample in 1..=MAX_BLOCKS {
            assert_eq!(queue.take(&mut block), Some(()));
            assert_eq!(block, [sample as u8]);
        }
        assert_eq!(queue.take(&mut block), None);
    }
}
