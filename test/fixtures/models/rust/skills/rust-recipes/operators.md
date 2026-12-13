# Operators such as + and ==, and ordering, for your own type
```rust
use std::cmp::Ordering;
use std::ops::{Add, Mul};

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Pair {
    pub a: i32,
    pub b: i32,
}

impl Add for Pair {
    type Output = Pair;

    fn add(self, other: Pair) -> Pair {
        Pair { a: self.a + other.a, b: self.b + other.b }
    }
}

impl Mul<i32> for Pair {
    type Output = Pair;

    fn mul(self, n: i32) -> Pair {
        Pair { a: self.a * n, b: self.b * n }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct Job {
    pub rank: u32,
    pub name: String,
}

impl Ord for Job {
    fn cmp(&self, other: &Self) -> Ordering {
        self.rank.cmp(&other.rank).then_with(|| self.name.cmp(&other.name))
    }
}

impl PartialOrd for Job {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}
```
