# A linked list, or other nodes that own the next one, with Option<Box<Node>>
`take()` moves a node out and leaves `None` behind. To look without changing, borrow with `as_ref` or `&`.
```rust
struct Node {
    value: i32,
    next: Option<Box<Node>>,
}

pub struct Chain {
    head: Option<Box<Node>>,
}

impl Chain {
    pub fn new() -> Self {
        Chain { head: None }
    }

    pub fn push(&mut self, value: i32) {
        let next = self.head.take();
        self.head = Some(Box::new(Node { value, next }));
    }

    pub fn pop(&mut self) -> Option<i32> {
        let node = self.head.take()?;
        self.head = node.next;
        Some(node.value)
    }

    pub fn sum(&self) -> i32 {
        let mut total = 0;
        let mut at = &self.head;
        while let Some(node) = at {
            total += node.value;
            at = &node.next;
        }
        total
    }
}
```
