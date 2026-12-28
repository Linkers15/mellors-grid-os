# Mellorix language guide

New to programming? Start with [Mellorix for beginners](../Store/Sources/learn/guide.md).

Source files end in `.mlx`. Statements end at the end of the line; `;` separates several on one line.

## Values

```
let fixed = 1              // cannot change
var count = 0              // can change
let text = "Hi ${count}"   // ${ } inserts any expression
let long = """
several lines
"""
let raw = `no ${escapes} here`
let list = [1, 2, ...others]
let map = {name: "Ann", "two words": 2, [key]: 3, ...more}
```

Types are `number`, `string`, `bool`, `null`, `list`, `map` and `function`. `null`, `false`, `0` and `""` count as false. Lists and maps are compared by their contents. Whole-number text such as `7` prints without a decimal point.

## Operators

`+ - * / % **`, `== != < <= > >=`, `&& || !` (or `and or not`), `??` (use the right side if the left is null), `?.` (null instead of an error), `a ? b : c`, `in`, `is`, `1..5` (without 5), `1..=5` (with 5), and `value |> f(x)`, which calls `f(value, x)`.

## Functions

```
fn add(a, b = 1) { return a + b }
fn double(x) => x * 2
add(2, b: 5)
list.map(fn(x) => x * 2)
```

Functions can be used above the line that declares them. They remember the variables around them.

## Control flow

```
if a { } else if b { } else { }
while a { }
for item in list { }
for i, item in list { }
for key, value in map { }
for n in 0..10 { }

let size = match n {
    0 => "none"
    1, 2 => "few"
    3..=9 => "some"
    _ if n < 0 => "impossible"
    _ => "many"
}

try { risky() } catch e { print(e.message, e.kind, e.line) } finally { }
throw error("Not found", "FileError")
```

## Types

```
type Shape {
    name = "shape"
    fn area() => 0
    fn describe() => "${self.name}: ${self.area()}"
}
type Square : Shape {
    side
    fn area() => self.side ** 2
}
Square(name: "box", side: 3).describe()   // box: 9
```

A method called `init` replaces the automatic constructor.

## Interfaces

A `view` is a function that collects the elements it creates. So does the `{ }` after a call:

```
use ui

var items = ["Milk"]

view Row(name) {
    ui.item(name, fn() { items.remove(name) })
}

ui.run(view() {
    ui.screen("List") {
        if items.length == 0 { ui.empty("cart", "Nothing to buy") }
        ui.section { for i in items { Row(i) } }
        ui.button("Add", fn() { items.push("Item ${items.length}") })
    }
})
```

After every tap, timer or other event the view runs again and the screen updates. There is nothing to refresh by hand. `ui.push(view)` opens another screen and Back closes it.

Every element accepts `padding`, `margin`, `width` (a number or `"fill"`), `height`, `grow`, `bg`, `gradient`, `glass`, `radius`, `border`, `opacity`, `onTap`, `menu` (a list of `{title, symbol, action, danger}` shown on a long press) and `key`. Give list rows a `key` that stays the same when the list changes.

Colors are `accent`, `text`, `muted`, `card`, `fill`, `bg`, a name such as `red`, or `"#RRGGBB"`. Symbols are [SF Symbols](https://developer.apple.com/sf-symbols/) names.

## APIs and files

Name the APIs a file needs at the top: `use ui, http, files`. Without that line the code does not compile, which is how Grid OS knows what a program can do before it runs. `math`, `json`, `time`, `random` and `codec` are always there.

`import "lib/tools.mlx" as tools` loads another file from the same app. Everything declared at the top level of that file is available on `tools`.

Calls such as `http.get` and `popups.confirm` wait for their answer, so code reads top to bottom. Use `http.fetch` to keep working while something downloads.

## Methods on values

- **Strings:** `length upper lower trim split lines chars contains startsWith endsWith replace slice indexOf repeat padStart padEnd code matches test`
- **Lists:** `length first last push pop shift unshift insert remove removeAt clear map filter each find findIndex some every reduce sort reverse join slice indexOf contains concat copy flat unique sum min max`
- **Maps:** `keys values entries size has get set delete copy merge`
- **Numbers:** `round fixed floor ceil abs clamp`
- **Everywhere:** `print typeof str num len error`

`sort` returns a new list and takes either a function giving each item's sort key or one comparing two items.
