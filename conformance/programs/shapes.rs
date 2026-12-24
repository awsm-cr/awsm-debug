use std::collections::BTreeMap;

#[inline(always)]
fn scale(x: i32) -> i32 {
    x.checked_mul(3).unwrap()
}

#[inline(always)]
fn twice(x: i32) -> i32 {
    scale(x) + scale(x + 1)
}

#[inline(never)]
fn divide(a: i32, b: i32) -> i32 {
    a / b
}

fn main() {
    let count = std::env::args().count() as i32;
    let mut map = BTreeMap::new();
    for i in 0..count + 5 {
        map.insert(i, format!("{}", twice(i)));
    }
    println!("{:?}", map);
    println!("{}", divide(twice(count), count - 1));
}
