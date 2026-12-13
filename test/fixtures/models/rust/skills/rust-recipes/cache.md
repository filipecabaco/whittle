# A queue, or a cache that drops the oldest or least recently used
A VecDeque keeps the order, with the next to go at the front.
```rust
use std::collections::{HashMap, VecDeque};

pub struct Recent {
    most: usize,
    values: HashMap<String, i32>,
    order: VecDeque<String>,
}

impl Recent {
    pub fn new(most: usize) -> Self {
        Recent { most, values: HashMap::new(), order: VecDeque::new() }
    }

    fn touch(&mut self, key: &str) {
        self.order.retain(|k| k != key);
        self.order.push_back(key.to_string());
    }

    pub fn read(&mut self, key: &str) -> Option<i32> {
        let value = self.values.get(key).copied()?;
        self.touch(key);
        Some(value)
    }

    pub fn write(&mut self, key: &str, value: i32) {
        if !self.values.contains_key(key) && self.values.len() >= self.most {
            if let Some(oldest) = self.order.pop_front() {
                self.values.remove(&oldest);
            }
        }
        self.values.insert(key.to_string(), value);
        self.touch(key);
    }
}
```
