# Taking a function or closure, or returning one
Use `F: Fn` to call it often, `FnMut` if it changes something, and `FnOnce` to call it once. Return `impl Fn`, with `move`.
```rust
pub fn twice<F: Fn(i32) -> i32>(f: F, n: i32) -> i32 {
    f(f(n))
}

pub fn adder(by: i32) -> impl Fn(i32) -> i32 {
    move |n| n + by
}

pub fn attempt<T, E>(mut f: impl FnMut() -> Result<T, E>, most: usize) -> Result<T, E> {
    let mut result = f();
    for _ in 1..most {
        if result.is_ok() {
            break;
        }
        result = f();
    }
    result
}

pub struct Handlers {
    list: Vec<Box<dyn Fn(&str) -> String>>,
}

impl Handlers {
    pub fn new() -> Self {
        Handlers { list: Vec::new() }
    }

    pub fn on(&mut self, f: impl Fn(&str) -> String + 'static) {
        self.list.push(Box::new(f));
    }

    pub fn fire(&self, what: &str) -> Vec<String> {
        self.list.iter().map(|f| f(what)).collect()
    }
}
```
