// Same 32 ms frames and adaptive noise floor as the Mac's SnapPair.
pub struct Pair {
    tick: i32,
    first: i32,
    blocked: i32,
    floor: f32,
}
impl Default for Pair {
    fn default() -> Self {
        Self {
            tick: 0,
            first: -100,
            blocked: 0,
            floor: 0.003,
        }
    }
}
impl Pair {
    pub fn consume(&mut self, samples: &[f32]) -> bool {
        let (mut energy, mut peak, mut edges, mut previous) = (0., 0f32, 0., 0.);
        for &x in samples {
            peak = peak.max(x.abs());
            energy += x * x;
            edges += (x - previous).abs();
            previous = x;
        }
        let rms = (energy / 512.).sqrt();
        self.tick += 1;
        let floor = self.floor;
        self.floor = 0.95 * floor + 0.05 * rms.min(0.025);
        if self.tick < self.blocked {
            return false;
        }
        if peak > 0.045f32.max(floor * 10.) && peak > 5. * rms && edges > peak * 4. {
            let gap = self.tick - self.first;
            if (6..=21).contains(&gap) {
                self.first = -100;
                self.blocked = self.tick + 32;
                return true;
            }
            if gap > 21 {
                self.first = self.tick
            }
        } else if self.tick - self.first > 2 && rms > 0.012f32.max(3. * floor) {
            self.first = -100
        }
        false
    }
}
#[test]
fn two_spaced_transients_only() {
    let mut p = Pair::default();
    let mut click = [0.; 512];
    click[..4].copy_from_slice(&[0.4, -0.3, 0.4, -0.3]);
    assert!(!p.consume(&click));
    for _ in 0..8 {
        assert!(!p.consume(&[0.; 512]));
    }
    assert!(p.consume(&click));
    assert!(!p.consume(&click));
}
