# A trait, structs that implement it, and a list of Box<dyn Trait>
```rust
pub trait Price {
    fn price(&self) -> f64;

    fn label(&self) -> String {
        format!("costs {}", self.price())
    }
}

pub struct Tea;

pub struct Cake {
    pub slices: u32,
}

impl Price for Tea {
    fn price(&self) -> f64 {
        1.5
    }
}

impl Price for Cake {
    fn price(&self) -> f64 {
        self.slices as f64 * 2.0
    }
}

pub fn total(things: &[Box<dyn Price>]) -> f64 {
    things.iter().map(|thing| thing.price()).sum()
}
```
