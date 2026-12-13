# A struct with new and methods that change it
`&self` only looks, and `&mut self` changes. Add `#[derive(Debug, Clone, PartialEq)]` so it can be copied and compared.
```rust
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Basket {
    items: Vec<(String, u32)>,
}

impl Basket {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn add(&mut self, name: &str, count: u32) {
        match self.items.iter_mut().find(|(n, _)| n == name) {
            Some((_, have)) => *have += count,
            None => self.items.push((name.to_string(), count)),
        }
    }

    pub fn total(&self) -> u32 {
        self.items.iter().map(|(_, n)| n).sum()
    }
}
```
