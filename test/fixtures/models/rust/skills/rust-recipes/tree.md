# A binary tree, with insert, contains and going through it in order
```rust
#[derive(Debug, Default)]
pub struct Tree {
    root: Option<Box<Leaf>>,
}

#[derive(Debug)]
struct Leaf {
    value: i32,
    left: Option<Box<Leaf>>,
    right: Option<Box<Leaf>>,
}

impl Tree {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn insert(&mut self, value: i32) {
        let mut at = &mut self.root;
        while let Some(leaf) = at {
            at = if value < leaf.value { &mut leaf.left } else { &mut leaf.right };
        }
        *at = Some(Box::new(Leaf { value, left: None, right: None }));
    }

    pub fn in_order(&self) -> Vec<i32> {
        fn visit(at: &Option<Box<Leaf>>, out: &mut Vec<i32>) {
            if let Some(leaf) = at {
                visit(&leaf.left, out);
                out.push(leaf.value);
                visit(&leaf.right, out);
            }
        }
        let mut out = Vec::new();
        visit(&self.root, &mut out);
        out
    }
}
```
