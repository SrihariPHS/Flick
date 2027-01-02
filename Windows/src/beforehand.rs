//! A read of the window in front, made while the person is still typing or talking, so that sending need not wait for it.

use std::time::{Duration, Instant};

const FRESH: Duration = Duration::from_millis(500);
const AGAIN: Duration = Duration::from_millis(300);
/// A slower window is read only once: the request would queue behind each further read.
const SLOW: Duration = Duration::from_millis(150);

pub struct Beforehand<T> {
    window: isize,
    at: Option<Instant>,
    cost: Duration,
    seen: Option<T>,
}

impl<T> Default for Beforehand<T> {
    fn default() -> Self { Beforehand { window: 0, at: None, cost: Duration::ZERO, seen: None } }
}

impl<T> Beforehand<T> {
    pub fn due(&self, window: isize, now: Instant) -> bool {
        if window == 0 { return false; }
        let Some(at) = self.at else { return true };
        self.window != window || self.cost <= SLOW && now.duration_since(at) >= AGAIN
    }

    /// A read is as old as its beginning.
    pub fn keep(&mut self, window: isize, began: Instant, now: Instant, seen: T) {
        *self = Beforehand { window, at: Some(began), cost: now.duration_since(began), seen: Some(seen) };
    }

    pub fn take(&mut self, window: isize, now: Instant) -> Option<T> {
        let was = std::mem::take(self);
        was.seen.filter(|_| was.window == window && was.at.is_some_and(|at| now.duration_since(at) <= FRESH))
    }

    pub fn forget(&mut self) { self.seen = None; }
    pub fn holds(&self) -> bool { self.seen.is_some() }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ms(n: u64) -> Duration { Duration::from_millis(n) }

    #[test]
    fn a_recent_read_of_the_same_window_is_used_once() {
        let t = Instant::now();
        let mut b = Beforehand::default();
        assert!(b.due(5, t) && !b.due(0, t));
        b.keep(5, t, t + ms(40), "seen");
        assert_eq!(b.take(5, t + ms(240)), Some("seen"));
        assert_eq!(b.take(5, t + ms(241)), None);
        b.keep(5, t, t + ms(40), "seen");
        assert_eq!(b.take(6, t + ms(100)), None);
        b.keep(5, t, t + ms(40), "seen");
        assert_eq!(b.take(5, t + ms(501)), None);
        b.keep(5, t, t + ms(600), "seen");
        assert_eq!(b.take(5, t + ms(601)), None);
    }

    #[test]
    fn it_is_read_again_while_they_go_on_but_a_slow_window_only_once() {
        let t = Instant::now();
        let mut b = Beforehand::default();
        b.keep(5, t, t + ms(40), ());
        assert!(!b.due(5, t + ms(299)) && b.due(5, t + ms(300)) && b.due(6, t + ms(50)));
        b.keep(5, t, t + ms(400), ());
        assert!(!b.due(5, t + ms(5000)) && b.due(6, t + ms(5000)));
        b.forget();
        assert!(!b.holds() && !b.due(5, t + ms(5000)));
    }
}
