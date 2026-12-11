# A generic struct or function, for any type T
Say what T must be able to do, such as `T: Clone + Ord`. Returning a reference or an Option of one needs no Clone.
```rust
pub struct Pile<T> {
    items: Vec<T>,
}

impl<T> Pile<T> {
    pub fn new() -> Self {
        Pile { items: Vec::new() }
    }

    pub fn add(&mut self, item: T) {
        self.items.push(item);
    }

    pub fn last(&self) -> Option<&T> {
        self.items.last()
    }
}

pub fn largest<T: PartialOrd + Copy>(items: &[T]) -> Option<T> {
    let mut best = *items.first()?;
    for &item in items {
        if item > best {
            best = item;
        }
    }
    Some(best)
}
```
