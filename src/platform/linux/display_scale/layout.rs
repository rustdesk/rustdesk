use super::UNSUPPORTED;
use hbb_common::{bail, ResultType};

#[derive(Clone, Copy)]
#[cfg_attr(test, derive(Debug, PartialEq))]
pub(super) struct Rect {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
}

impl Rect {
    fn right(self) -> i64 {
        i64::from(self.x) + i64::from(self.width)
    }

    fn bottom(self) -> i64 {
        i64::from(self.y) + i64::from(self.height)
    }

    fn overlaps_x(self, other: Self) -> bool {
        i64::from(self.x) < other.right() && i64::from(other.x) < self.right()
    }

    fn overlaps_y(self, other: Self) -> bool {
        i64::from(self.y) < other.bottom() && i64::from(other.y) < self.bottom()
    }

    fn overlaps(self, other: Self) -> bool {
        self.overlaps_x(other) && self.overlaps_y(other)
    }

    fn adjacent(self, other: Self) -> bool {
        ((self.right() == i64::from(other.x) || other.right() == i64::from(self.x))
            && self.overlaps_y(other))
            || ((self.bottom() == i64::from(other.y) || other.bottom() == i64::from(self.y))
                && self.overlaps_x(other))
    }

    fn span(self, axis: usize) -> (i64, i64) {
        if axis == 0 {
            (i64::from(self.x), self.right())
        } else {
            (i64::from(self.y), self.bottom())
        }
    }
}

fn span(rects: &[Rect], indices: &[usize], axis: usize) -> (i64, i64) {
    indices.iter().fold((i64::MAX, i64::MIN), |(lo, hi), &i| {
        let (start, end) = rects[i].span(axis);
        (lo.min(start), hi.max(end))
    })
}

fn components(rects: &[Rect]) -> Vec<Vec<usize>> {
    let mut groups = Vec::new();
    let mut seen = vec![false; rects.len()];
    for i in 0..rects.len() {
        if seen[i] {
            continue;
        }
        let mut group = vec![i];
        seen[i] = true;
        let mut j = 0;
        while j < group.len() {
            for k in 0..rects.len() {
                if !seen[k] && rects[group[j]].adjacent(rects[k]) {
                    seen[k] = true;
                    group.push(k);
                }
            }
            j += 1;
        }
        group.sort_unstable();
        groups.push(group);
    }
    groups
}

#[derive(PartialEq)]
struct Split {
    axis: usize,
    first: Vec<usize>,
    second: Vec<usize>,
    aligned: Option<(usize, usize)>,
}

fn split(rects: &[Rect], indices: &[usize]) -> ResultType<Split> {
    let mut best = None;
    for axis in 0..2 {
        let mut cuts: Vec<_> = indices.iter().map(|&i| rects[i].span(axis).0).collect();
        cuts.sort_unstable();
        cuts.dedup();
        for cut in cuts.into_iter().skip(1) {
            let (first, second): (Vec<_>, Vec<_>) = indices
                .iter()
                .copied()
                .partition(|&j| rects[j].span(axis).0 < cut);
            if span(rects, &first, axis).1 > cut {
                continue;
            }
            let contacts = first
                .iter()
                .copied()
                .filter(|&i| rects[i].span(axis).1 == cut)
                .flat_map(|a| {
                    second
                        .iter()
                        .copied()
                        .filter(move |&b| rects[a].adjacent(rects[b]))
                        .map(move |b| (a, b))
                });
            // Prefer balanced groups, then the seam with fewer contacts. Resolve ties
            // geometrically so reordering compositor outputs leaves the same split.
            let rank = (
                first.len().abs_diff(second.len()),
                contacts.clone().count(),
                axis,
                cut,
            );
            if best.as_ref().is_some_and(|(previous, _)| *previous <= rank) {
                continue;
            }
            let cross = 1 - axis;
            let aligned = if span(rects, &first, cross).0 == span(rects, &second, cross).0 {
                None
            } else {
                contacts
                    .filter(|&(a, b)| rects[a].span(cross).0 == rects[b].span(cross).0)
                    .min_by_key(|&(a, _)| rects[a].span(cross).0)
            };
            best = Some((
                rank,
                Split {
                    axis,
                    first,
                    second,
                    aligned,
                },
            ));
        }
    }
    best.map(|(_, split)| split)
        .ok_or_else(|| UNSUPPORTED.into())
}

fn arrange(current: &[Rect], indices: &[usize], next: &mut [Rect]) -> ResultType<()> {
    if indices.len() < 2 {
        return Ok(());
    }
    let cut = split(current, indices)?;
    arrange(current, &cut.first, next)?;
    arrange(current, &cut.second, next)?;
    for axis in 0..2 {
        let (first, first_end) = span(current, &cut.first, axis);
        let (second, second_end) = span(current, &cut.second, axis);
        let (next_first, next_first_end) = span(next, &cut.first, axis);
        let (next_second, next_second_end) = span(next, &cut.second, axis);
        let distance = if axis == cut.axis {
            next_first_end - next_first + (second - first_end)
        } else if let Some((i, j)) = cut.aligned {
            next[i].span(axis).0 - next_first - (next[j].span(axis).0 - next_second)
        } else {
            // Preserve the exact fractional offset on the shared edge. Rounding would
            // erase part of the offset before the next change or disconnect restoration.
            let (old, new) = if first <= second {
                (first_end - first, next_first_end - next_first)
            } else {
                (second_end - second, next_second_end - next_second)
            };
            let numerator = i128::from(second - first) * i128::from(new);
            if numerator % i128::from(old) != 0 {
                bail!(UNSUPPORTED);
            }
            // The distance between two nonnegative compositor coordinates must fit i32.
            i64::from(i32::try_from(numerator / i128::from(old)).map_err(|_| UNSUPPORTED)?)
        };
        let origin = first.min(second) - distance.min(0);
        for (group, delta) in [
            (&cut.first, origin - next_first),
            (&cut.second, origin + distance - next_second),
        ] {
            for &i in group {
                let coordinate = if axis == 0 {
                    &mut next[i].x
                } else {
                    &mut next[i].y
                };
                *coordinate =
                    i32::try_from(i64::from(*coordinate) + delta).map_err(|_| UNSUPPORTED)?;
            }
        }
    }
    // A different decomposition on the next snapshot would interpret these offsets
    // differently and could not reconstruct the original layout on disconnect.
    if split(next, indices)? != cut {
        bail!(UNSUPPORTED);
    }
    Ok(())
}

pub(super) fn plan(
    current: &[Rect],
    sizes: &[(i32, i32)],
    limit: (i32, i32),
) -> ResultType<Vec<Rect>> {
    if current.is_empty()
        || current.len() != sizes.len()
        || current
            .iter()
            .any(|r| r.x < 0 || r.y < 0 || r.width <= 0 || r.height <= 0)
        || sizes.iter().any(|&(w, h)| w <= 0 || h <= 0)
    {
        bail!(UNSUPPORTED);
    }
    let mut next: Vec<_> = current
        .iter()
        .zip(sizes)
        .map(|(r, &(width, height))| Rect {
            width,
            height,
            ..*r
        })
        .collect();
    let groups = components(current);
    for group in &groups {
        if group
            .iter()
            .any(|&i| (current[i].width, current[i].height) != sizes[i])
        {
            arrange(current, group, &mut next)?;
        }
    }
    if components(&next) != groups
        || next.iter().enumerate().any(|(i, r)| {
            r.x < 0
                || r.y < 0
                || r.right() > i64::from(limit.0)
                || r.bottom() > i64::from(limit.1)
                || (0..i).any(|j| r.overlaps(next[j]) || current[i].overlaps(current[j]))
        })
    {
        bail!(UNSUPPORTED);
    }
    Ok(next)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rectangles(values: &[(i32, i32, i32, i32)]) -> Vec<Rect> {
        values
            .iter()
            .map(|&(x, y, width, height)| Rect {
                x,
                y,
                width,
                height,
            })
            .collect()
    }

    fn planned(current: &[Rect], sizes: &[(i32, i32)]) -> Vec<Rect> {
        plan(current, sizes, (131072, 131072)).unwrap()
    }

    #[test]
    fn offset_survives_scaling_and_restoration() {
        let original = rectangles(&[(0, 0, 1920, 1080), (1920, 800, 1920, 1080)]);
        let scaled = planned(&original, &[(960, 540), (1920, 1080)]);
        assert_eq!((scaled[1].x, scaled[1].y), (960, 400));
        assert_eq!(planned(&scaled, &[(1920, 1080); 2]), original);
    }

    #[test]
    fn original_after_consecutive_scale_changes() {
        for values in [
            [
                (1920, 0, 3840, 2160),
                (1920, 2160, 3840, 2160),
                (0, 2700, 1920, 1080),
                (840, 240, 1080, 1920),
            ],
            [
                (0, 0, 1920, 1080),
                (0, 1080, 1080, 1920),
                (1920, 0, 3840, 2160),
                (1920, 2160, 1280, 720),
            ],
        ] {
            for transpose in [false, true] {
                let current = rectangles(&values.map(|(x, y, w, h)| {
                    if transpose {
                        (y, x, h, w)
                    } else {
                        (x, y, w, h)
                    }
                }));
                let original: Vec<_> = current.iter().map(|r| (r.width, r.height)).collect();
                for scales in [&[200][..], &[150, 125]] {
                    let mut scaled = current.clone();
                    let mut sizes = original.clone();
                    for percent in scales {
                        sizes[2] = (original[2].0 * 100 / percent, original[2].1 * 100 / percent);
                        scaled = planned(&scaled, &sizes);
                    }
                    assert_eq!(planned(&scaled, &original), current);
                }
            }
        }
    }

    #[test]
    fn batch_restore_preserves_stacked_display_positions() {
        let original = rectangles(&[(0, 1080, 1920, 1080), (0, 0, 1920, 1080)]);
        let first = planned(&original, &[(1920, 1080), (960, 540)]);
        let both = planned(&first, &[(960, 540), (960, 540)]);
        let restored = planned(&both, &[(1920, 1080), (1920, 1080)]);
        assert_eq!(restored, original);
    }

    #[test]
    fn originals_preserve_other_targets_and_batch_mode_changes() {
        let current = rectangles(&[
            (0, 0, 1280, 720),
            (0, 720, 1280, 720),
            (1280, 0, 2560, 1440),
            (1280, 1440, 2560, 1440),
        ]);
        let original: Vec<_> = current.iter().map(|r| (r.width, r.height)).collect();
        let mut sizes = original.clone();
        sizes[0] = (640, 360);
        let first = planned(&current, &sizes);
        sizes[2] = (1280, 720);
        let both = planned(&first, &sizes);
        for order in [[0, 2], [2, 0]] {
            let mut desired = sizes.clone();
            desired[order[0]] = original[order[0]];
            let next = planned(&both, &desired);
            assert_eq!(
                (next[order[1]].width, next[order[1]].height),
                sizes[order[1]]
            );
            assert_eq!(planned(&next, &original), current);
        }
        // A mode change and restoring a pre-existing 50% scale can enlarge
        // several screens at once; no intermediate per-screen layout is needed.
        let larger = vec![(3840, 2160), (1280, 720), (5120, 2880), (2560, 1440)];
        let changed = planned(&both, &larger);
        assert_eq!(planned(&changed, &original), current);
        assert!(plan(&current, &larger, (1920, 1080)).is_err());
    }

    #[test]
    fn preserves_reachable_layouts_or_rejects_the_change() {
        for (rects, size, expected) in [
            (
                vec![
                    (0, 0, 1920, 1080),
                    (1920, 0, 1920, 1080),
                    (0, 1080, 3840, 1080),
                ],
                (1280, 720),
                Some(vec![(0, 0), (1280, 0), (0, 1080)]),
            ),
            (
                vec![
                    (0, 0, 1080, 1920),
                    (0, 1920, 1080, 1920),
                    (1080, 0, 1080, 3840),
                ],
                (720, 1280),
                Some(vec![(0, 0), (0, 1280), (1080, 0)]),
            ),
            (
                vec![(-1920, 0, 1920, 1080), (0, 0, 1920, 1080)],
                (1280, 720),
                None,
            ),
            (
                vec![(0, 0, 100, 100), (300, 0, 100, 100)],
                (50, 50),
                Some(vec![(0, 0), (300, 0)]),
            ),
            (
                vec![(0, 0, 100, 100), (100, 50, 100, 50)],
                (50, 50),
                Some(vec![(0, 0), (50, 25)]),
            ),
            (vec![(0, 0, 100, 100), (100, 51, 100, 50)], (50, 50), None),
            (vec![(0, 0, 100, 100), (50, 0, 100, 100)], (50, 50), None),
            (
                vec![(i32::MAX - 100, 0, 100, 100), (i32::MAX, 0, 100, 100)],
                (200, 100),
                None,
            ),
        ] {
            let current = rectangles(&rects);
            let mut sizes: Vec<_> = current.iter().map(|r| (r.width, r.height)).collect();
            sizes[0] = size;
            let result = plan(&current, &sizes, (i32::MAX, i32::MAX));
            match expected {
                Some(positions) => {
                    let next = result.unwrap();
                    assert_eq!(
                        next.iter().map(|r| (r.x, r.y)).collect::<Vec<_>>(),
                        positions
                    );
                    assert_eq!((next[0].width, next[0].height), size);
                }
                None => assert!(result.is_err()),
            }
        }
    }
}
