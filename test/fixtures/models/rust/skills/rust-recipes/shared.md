# Something shared by many threads and cloned, with Arc and Mutex
Clones of an Arc are all the same thing. `#[derive(Clone)]` lets it be cloned. `&self` is enough to change it, as the Mutex looks after that.
```rust
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

#[derive(Clone, Default)]
pub struct Scores {
    inner: Arc<Mutex<HashMap<String, u32>>>,
}

impl Scores {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn set(&self, name: &str, score: u32) {
        self.inner.lock().unwrap().insert(name.to_string(), score);
    }

    pub fn get(&self, name: &str) -> Option<u32> {
        self.inner.lock().unwrap().get(name).copied()
    }
}
```
