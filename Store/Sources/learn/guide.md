# Mellorix for beginners

Learn to write your own Grid OS apps. You do not need to have programmed before. Each lesson has a whole program that works, so you can copy it, run it, and then change it to see what happens. Changing things is how you learn fastest, and you cannot break anything.

## Get ready

You write apps on your phone, in the Mellorix IDE.

- Open **Settings > Developer** and turn on **Developer Mode**.
- Go to the Home Screen and open **Mellorix IDE**.
- Copy a program from this guide, then tap **Paste AI code** in the IDE. Despite its name, it works for any code. Give the app a name.
- Tap the play button to run it. Grid OS asks to install your app the first time, and to update it after that.

To change the program, open the project, tap **main.mlx**, edit it, and tap play again.

If a line turns red, the text below the code says what is wrong and on which line. Nothing is ruined. Fix the line and carry on.

## Your first app

```mellorix
use ui

ui.run(view() {
    ui.screen("My app") {
        ui.text("Hello!")
        ui.text("I made this.", size: 30, color: "orange")
    }
})
```

What each part does:

- **use ui** says which parts of Grid OS the app needs. **ui** is for anything on the screen.
- **ui.run** shows your app. Everything inside it is the screen.
- **ui.screen** makes a page with a title.
- **ui.text** puts words on it. Words go inside "double quotes".
- **size** and **color** are extras. Each has a name, a colon and a value.

The curly braces { } hold things together. Every { needs a } to close it.

**Try it:** change the words, add a third line of text, and make one of them green.

## Remember things

An app needs to remember things, such as a score. It keeps them in **variables**. A variable is a name for a value.

```mellorix
use ui

var taps = 0

ui.run(view() {
    ui.screen("Counter") {
        ui.text("You tapped ${taps} times", size: 24)
        ui.button("Tap me", fn() { taps += 1 })
        ui.button("Start again", fn() { taps = 0 })
    }
})
```

- **var taps = 0** makes a variable called taps that starts at 0.
- **taps += 1** adds one to it.
- **${taps}** puts its value in the middle of some text.
- **fn() { … }** is a job to do later. Here, when the button is tapped.

You never tell the screen to update. When a variable changes, the screen redraws by itself.

Use **let** instead of **var** for something that never changes. Then Mellorix warns you if you change it by accident.

**Try it:** add a button that takes one away, and one that adds ten.

## Ask and decide

This app asks for something, then decides what to say.

```mellorix
use ui

var name = ""
var age = ""

ui.run(view() {
    ui.screen("About you") {
        ui.input(name, fn(v) { name = v }, placeholder: "Your name")
        ui.input(age, fn(v) { age = v }, placeholder: "Your age", keyboard: "number")

        if name == "" {
            ui.text("Type your name first.")
        } else if num(age, 0) >= 18 {
            ui.text("Hello ${name}, you are an adult.")
        } else {
            ui.text("Hello ${name}!")
        }
    }
})
```

- **ui.input** is a box to type in. Its job gets the new text as **v** and stores it.
- **if** does something only when the check is true. **else** is for when it is not.
- **==** asks whether two things are the same. A single **=** stores a value.
- **num(age, 0)** turns typed text into a number, or gives 0 if it is not one.

Other checks are **!=** (not the same), **<**, **>**, **<=** and **>=**. Join them with **&&** (and) or **||** (or).

**Try it:** say something special when the name is your own.

## Lists

A **list** holds many values in order. A **loop** does something with each of them.

```mellorix
use ui

var foods = ["Apples", "Bread", "Milk"]
var typed = ""

fn add() {
    if typed.trim() == "" { return }
    foods.push(typed.trim())
    typed = ""
}

ui.run(view() {
    ui.screen("Shopping") {
        ui.row(gap: 8) {
            ui.input(typed, fn(v) { typed = v }, placeholder: "Add something", onSubmit: add)
            ui.button("Add", add)
        }
        ui.section("${foods.length} things to buy") {
            for i, food in foods {
                ui.item(food, fn() { foods.removeAt(i) }, key: "${i}")
            }
        }
        ui.text("Tap one to remove it.", color: "muted")
    }
})
```

- **[ ]** makes a list. **foods.push** adds to the end and **foods.removeAt** takes one out.
- **for i, food in foods** runs once for each thing. **i** is its position, and counting starts at 0.
- **fn add()** gives a job a name, so the button and the keyboard can both use it.
- **return** stops the job early. Here, it ignores empty text.
- **key** helps Grid OS tell rows apart. Give one to every row you make in a loop.

**Try it:** sort the list with **foods = foods.sort()** when something is added.

## Your own building blocks

When something repeats, give it a name. Use **fn** for work and **view** for a piece of screen.

```mellorix
use ui

let price = 12.5
var people = 2
var percent = 15

fn tip(amount, rate) {
    return amount * rate / 100
}

view Line(label, value) {
    ui.row {
        ui.text(label)
        ui.spacer()
        ui.text("$${value.fixed(2)}", weight: "bold")
    }
}

ui.run(view() {
    let total = price * people + tip(price * people, percent)
    ui.screen("Lunch") {
        ui.text("People: ${people}")
        ui.slider(people, fn(v) { people = v }, min: 1, max: 10, step: 1)
        ui.text("Tip: ${percent}%")
        ui.slider(percent, fn(v) { percent = v }, min: 0, max: 30, step: 5)
        ui.card {
            Line("Food", price * people)
            Line("Tip", tip(price * people, percent))
            Line("Total", total)
        }
    }
})
```

- **tip(amount, rate)** takes two values and gives one back with **return**.
- **Line** draws a row with a label and a price. It is used three times but written once.
- **fixed(2)** shows two digits after the point, which is right for money.

**Try it:** add a line that shows what each person pays.

## Several facts about one thing

A **map** keeps facts together under names. Lists of maps are how most apps store what they know.

```mellorix
use ui

var pets = [
    {name: "Luna", kind: "Cat", fed: false},
    {name: "Max", kind: "Dog", fed: true},
    {name: "Coco", kind: "Parrot", fed: false},
]

ui.run(view() {
    let hungry = pets.filter(fn(p) => !p.fed)
    ui.screen("Pets") {
        ui.text(hungry.length == 0 ? "Everyone has eaten!" : "${hungry.length} still hungry", size: 22)
        ui.section {
            for i, pet in pets {
                ui.item(pet.name, key: "${i}", subtitle: pet.kind) {
                    ui.toggle(pet.fed, fn(v) { pet.fed = v })
                }
            }
        }
    }
})
```

- **{name: "Luna", kind: "Cat"}** is a map. Read a fact with a dot, as in **pet.name**.
- **filter** makes a new list with only the ones that pass a check.
- **!p.fed** means not fed.
- **a ? b : c** is a short if: b when a is true, otherwise c.

**Try it:** add an age to every pet and show it next to the kind.

## Save it

Variables are forgotten when an app closes. **files** keeps things for next time.

```mellorix
use ui, files

var notes = files.exists("notes.json") ? json.parse(files.read("notes.json")) : []
var typed = ""

fn save() { files.write("notes.json", json.stringify(notes)) }

fn add() {
    if typed.trim() == "" { return }
    notes.push({text: typed.trim(), when: time.now()})
    typed = ""
    save()
}

ui.run(view() {
    ui.screen("Quick notes") {
        ui.input(typed, fn(v) { typed = v }, placeholder: "Write a note", onSubmit: add)
        ui.section {
            for i, note in notes {
                ui.item(note.text, key: "${i}", subtitle: time.date(note.when), menu: [
                    {title: "Delete", symbol: "trash", danger: true, action: fn() { notes.removeAt(i); save() }},
                ])
            }
        }
    }
})
```

- **json.stringify** turns a list into text that can be saved. **json.parse** turns it back.
- The first line reads the file if there is one, and otherwise starts with an empty list.
- **menu** adds choices when you press and hold a row.

Remember to call **save()** after every change. Only your app can see its files.

**Try it:** close the app from the app switcher, open it again, and check that your notes are still there.

## Talk to the person

**popups** show messages and ask questions. Your app waits for the answer.

```mellorix
use ui, popups

let colors = ["Red", "Green", "Blue"]
var chosen = "nothing yet"

fn pick() {
    let i = popups.choose("Which color?", colors)
    if i != null { chosen = colors[i] }
}

fn rename() {
    let answer = popups.prompt("What should it be called?")
    if answer != null && answer != "" { chosen = answer }
}

fn forget() {
    if popups.confirm("Forget your choice?") { chosen = "nothing yet" }
}

ui.run(view() {
    ui.screen("Choices") {
        ui.text("You chose ${chosen}", size: 22)
        ui.button("Pick a color", pick)
        ui.button("Type your own", rename, kind: "tinted")
        ui.button("Forget", forget, danger: true, kind: "tinted")
    }
})
```

- **choose** gives the position in the list, **prompt** gives text, and **confirm** gives true or false.
- If the person cancels, choose and prompt give **null**, which means nothing. Always check for it.

**Try it:** show **popups.toast("Done")** after a choice.

## Use time

**system.every** repeats a job. This is how timers, clocks and animations work.

```mellorix
use ui, system

var left = 10
var timer = null

fn tick() {
    left -= 1
    if left == 0 {
        system.cancel(timer)
        timer = null
        system.haptic("success")
    }
}

fn start() {
    if timer != null { return }
    left = 10
    timer = system.every(1000, tick)
}

ui.run(view() {
    ui.screen("Countdown") {
        ui.column(align: "center", width: "fill", gap: 20) {
            ui.text(left == 0 ? "Time is up!" : "${left}", size: 60, weight: "bold")
            ui.button("Start", start, disabled: timer != null)
        }
    }
})
```

- Times are in thousandths of a second, so 1000 is one second.
- **every** gives back a number for the timer. Keep it, so **system.cancel** can stop it.
- **system.after** works the same way, but runs only once.

**Try it:** let the person choose how long to count with a slider.

## Make a game

**gfx** draws shapes on a canvas. This game uses everything so far.

```mellorix
use ui, gfx, system

let size = 320
var target = {x: 160, y: 160}
var score = 0
var left = 20

fn move() { target = {x: random.int(30, size - 30), y: random.int(30, size - 30)} }

fn touch(e) {
    if e.type != "down" || left <= 0 { return }
    let dx = e.x - target.x
    let dy = e.y - target.y
    if math.sqrt(dx * dx + dy * dy) < 28 {
        score += 1
        system.haptic("light")
        move()
    }
}

fn restart() { score = 0; left = 20; move() }

system.every(1000, fn() { if left > 0 { left -= 1 } })

ui.run(view() {
    ui.screen("Tap the dot") {
        ui.text("Score ${score}, ${left} seconds left", size: 20)
        gfx.canvas(size, size, onTouch: touch, draw: fn(c) {
            gfx.rect(0, 0, size, size, "#1B1F3B", radius: 16)
            if left > 0 {
                gfx.circle(target.x, target.y, 24, "orange")
            } else {
                gfx.text("Time is up!", size / 2, size / 2, "white", size: 32, align: "center")
            }
        })
        if left <= 0 { ui.button("Play again", restart) }
    }
})
```

- Positions are counted from the top left corner. **x** goes right and **y** goes down.
- **draw** paints the whole picture again each time something changes.
- **touch** gets where the finger is. The sum with **sqrt** works out how far that is from the dot.
- **random.int(1, 6)** gives a surprise number, like rolling a die.

**Try it:** make the dot smaller as the score goes up.

## Fix mistakes and keep going

Every programmer makes mistakes all day. Grid OS tells you what it found and where.

- **Unknown name 'x'** means a word is misspelled, or a variable was never made with var.
- **Add 'use popups' at the top** means you used something without listing it. Add it to the use line.
- **'x' cannot change** means you made it with let. Use var instead.
- **A '{' is never closed** means a } is missing. Count them from the end of the program.
- **Cannot read 'x' of null** means you used something that is not there. Check for null first.
- **You did not allow…** means a permission was turned off. Change it in Settings > Apps.

The **Fix** button repairs many slips by itself. If something odd happens, show the value on the screen with ui.text to see what it really is.

Where to go next:

- Tap the **hammer** in the IDE to build your app as an .mgapp file you can share.
- Tap the **book** in the IDE to look up everything Grid OS can do.
- Start a new project from a template, such as a web page or internet data.
- Read the code of real apps. Every app in GridStore is on GitHub, in the Store/Sources folder.

The best next step is to make something you want for yourself, however small.
