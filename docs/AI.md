# Write apps with an AI model on your iPhone

This guide sets up a private AI model on an iPhone 17e that already knows Mellorix. It writes apps and device management profiles, works without internet once set up, and costs nothing.

It uses Google's Gemma 4 in [PocketPal AI](https://apps.apple.com/app/pocketpal-ai/id6502579498), a free, open-source app. The model file made here is changed in four ways:

- **It knows Mellorix.** The [instructions](../SystemApps/ide/ai-prompt.txt) are built in. Requests for apps and for profiles get different ones, so they are never mixed up.
- **It has a library.** 23 tested [example programs](../scripts/ai-examples) are inside. The model sees the two closest to what you ask for. For a profile it sees the keys that fit your words.
- **It is steadier.** Chat apps pick words with some chance, which is good for stories and bad for code. That is turned down inside the file, so you do not have to change any setting.
- **It plans first.** A few lines about what you will type, see and tap, which PocketPal shows as thinking.

## Which model

| | E2B (start here) | E4B |
|---|---|---|
| Size | 3.1 GB | 5.0 GB |
| On an iPhone 17e (8 GB of memory) | Fits | Tight. iOS may close PocketPal |
| Free of mistakes as written, out of 16 new requests | 12 | 11 |
| Free of mistakes after Paste AI code | 16 | 15 |
| Also ran with every button pressed | 16 | 14 |

Twelve of the requests were for apps and four for profiles, none of them seen before, with PocketPal's usual settings. Use **Paste AI code** instead of pasting by hand: it is what closes the gap. If it cannot save an answer, it says so and offers **Copy for AI**.

Free of mistakes does not mean the app does everything you had in mind. A model this small forgets things, above all in larger games. Say what is missing in the same chat, and it adds it.

## 1. Make the model file

1. Open the [Make AI model file](https://github.com/Linkers15/mellors-grid-os/actions/workflows/ai-model.yml) page on GitHub and sign in.
2. Tap **Run workflow**, choose **E2B**, and tap the green button. It takes about 5 minutes.
3. Open the finished run on your iPhone in Safari. Under **Artifacts**, tap **Mellorix-Gemma-4-E2B.gguf**. Use Wi-Fi.

The file is saved in **Files > Downloads**. PocketPal makes its own copy, so have twice the file's size free, and delete the download afterwards.

## 2. Set up PocketPal

1. Install **PocketPal AI** from the App Store.
2. In **Settings > Model Initialization Settings**, set **Context Size** to **8192**. This matters most: the usual 2048 is smaller than the Mellorix instructions, so the model would never see all of them.
3. In **Models**, tap **+**, then **Add Local Model**, and choose the file.
4. Tap **Load** on the model.
5. Leave the other settings as they are, and the system prompt empty.

To check it, ask *"What do you write?"* The answer should mention Mellorix.

If PocketPal closes while loading, close your other apps and try again, or use E2B instead of E4B.

## 3. Make an app

1. Say what you want, with the details that matter: *"Make a tip calculator with buttons for 10, 15 and 20 percent, and split the bill between people."*
2. Copy the whole answer.
3. In Grid OS, open **Mellorix IDE** and tap **Paste AI code**. It finds the code, puts right what is wrong, and tries the app out of sight: it opens it and presses every button. Then it tells you what it changed and whether anything still goes wrong.
4. Tap play to try it, or the hammer to build an `.mgapp`.

If something is still wrong:

- **The try-out found a problem:** tap **Copy for AI**, paste it in the same chat, and paste the new answer into a new project.
- **While it runs:** go back to the project. It shows what went wrong, with its own **Copy for AI**.
- **It works, but not as you wanted:** tell the model what is different from what you expected.

Start a **new chat for each app**. Long chats fill the model's memory, and the instructions are the first thing to go.

## 4. Make a device management profile

Ask, for example: *"Write a device management profile for my family that blocks the camera and youtube.com, and needs code 2468 to remove."* Copy the answer and tap **Paste AI code**. Grid OS checks it, tells you in words what it would do, and saves it in Documents. Then add it in **Settings > Device management**.

Read that list before you add a profile. Models sometimes add rules nobody asked for.

## Other apps and computers

The file works in anything built on llama.cpp that uses the template inside the model, such as LM Studio or `llama-server --jinja`. Apps with their own model format, such as Google AI Edge Gallery, cannot open it. There, tap **Copy AI prompt** in the IDE and use it as the system prompt, with a context of at least 8192.

To make the file on a computer: `pip install gguf`, then `python3 scripts/make-ai-model.py gemma.gguf mellorix.gguf`.
