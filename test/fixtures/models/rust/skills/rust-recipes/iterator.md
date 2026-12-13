# An iterator of your own, with Iterator and next
Return what's there now, after getting ready for the next. `None` ends it.
```rust
pub struct Countdown {
    left: u32,
}

impl Countdown {
    pub fn new(from: u32) -> Self {
        Countdown { left: from }
    }
}

impl Iterator for Countdown {
    type Item = u32;

    fn next(&mut self) -> Option<u32> {
        if self.left == 0 {
            return None;
        }
        let now = self.left;
        self.left -= 1;
        Some(now)
    }
}
```
