# Work split among threads
Scoped threads can borrow, so nothing needs cloning. A chunk can't be of size zero.
```rust
use std::thread;

pub fn biggest(numbers: &[i64], threads: usize) -> Option<i64> {
    let size = numbers.len().div_ceil(threads.max(1)).max(1);
    thread::scope(|s| {
        let handles: Vec<_> = numbers
            .chunks(size)
            .map(|chunk| s.spawn(move || chunk.iter().copied().max()))
            .collect();
        handles.into_iter().filter_map(|h| h.join().unwrap()).max()
    })
}
```
To keep the results in order, join the handles in order, as here. To send results as they come, use `std::sync::mpsc::channel()`, with `tx.clone()` for each thread, and `drop(tx)` before reading them.
