# Mac Apps

Keepers see and use the apps of the Mac that masc runs on. One call does several
steps in a window, shows it in between and says what each step did. The app stays
behind whatever is in front, and the cursor of the person at the Mac does not
move.

The Korean guide says how to set it up and what to look out for:
[맥 앱 쓰기](../../docs/guides/mac-apps.md).

## Install in a workspace

masc brings the worker (`masc-addon-worker mac-apps`). It needs macOS 26 or newer
and nothing else. Put [this declaration](../../docs/examples/lane-addons/mac-apps.toml)
into `.masc/config/lane-addons/`, or paste it into **Lanes → Add-ons**. Install the
package once: two installations with the same tools are both left out of what
Keepers can call.

macOS asks for two permissions, in **System Settings → Privacy & Security**:

| Permission | Without it |
| --- | --- |
| Accessibility | No elements, no menus, and no steps. |
| Screen & System Audio Recording | No pictures, and windows have no titles. |

macOS keeps them for the app that masc was started in, such as a terminal, and not
for masc. The add-on's card and `mac_windows` name that app. It has to be started
again after a permission has changed.

`arguments` can hold three options. The last of several wins.

| Option | What it says |
| --- | --- |
| `--picture-edge` | The longest side of a picture, in pixels. |
| `--picture-patches` | How many squares of 28 pixels a picture has at most. |
| `--longest-run` | Seconds after which a run begins no further step. |

The first two are what every Claude model takes without making the picture smaller
([Resolution and token cost](https://platform.claude.com/docs/en/build-with-claude/vision)).
Claude 4.7 and later take 2576 and 4784. Those pictures show more of a large
window and cost up to three times as many tokens.

## What a Keeper calls

| Tool | What it does |
| --- | --- |
| `mac_windows` | Lists the apps with open windows and the number of each window. |
| `mac_look` | Shows a window: a picture, and the elements in view with their numbers, names, values and places. It also shows one element with all of its text, a part of the window as sharp as the screen draws it, and what is in the menu bar. |
| `mac_run` | Does steps in a window and ends with a picture and with what is new or has changed. |

`mac_run` takes these steps:

| Step | What it does |
| --- | --- |
| `open` | Starts an app or finds the one that runs, with a file if it is given one, and goes on in its window. |
| `click` | Presses an element or a place, with any button, up to three times, with keys held. |
| `drag`, `hover`, `scroll` | What a hand does with a pointer. |
| `fill` | Replaces what a field holds, or sets a slider. |
| `keyboard.type`, `keyboard.press` | Writes where the caret is, or presses one key with others held. |
| `menu` | Chooses from the menu bar, a pop up button or a right click, by the titles. |
| `waitForQuiet`, `waitForText`, `waitForWindow`, `waitForTimeout` | Until nothing moves, until a text comes up, until a window opens and then in that one, or for so many milliseconds. |
| `screenshot` | Shows the window, or a part of it, at that point. |

Runs in one app take turns, also between Keepers. Runs in different apps go on at
the same time, except those with `front`, of which there is one at a time.

## How a step reaches the app

An element is asked to do what it offers a screen reader: to be pressed, to take a
text, to open its menu. Where it offers nothing, and for a place, the worker sends
the app a pointer event that names the window it is meant for. macOS has that field
and does not document it. When a version of macOS stops taking it, a step says so,
and `front` still works: there the events are the ordinary ones.

An app built with Electron, such as Slack or VS Code, tells of its page only to a
screen reader that has made itself known. The worker does so once for every app
that a Keeper uses. Electron
[waits two seconds](https://github.com/electron/electron/blob/main/shell/browser/mac/electron_application.mm)
before it begins, so the first look at such an app takes that much longer.

The worker reads the window that a Keeper names, and keeps nothing after it stops.

## Check it on macOS

The checks of a pull request run on Linux and play a Mac. This mode uses real apps
on a machine of GitHub, and compares what reached them with what the worker said:

```sh
gh workflow run lane-addon-images.yml --ref <branch> -f mode=mac_apps
```

It keeps every answer and every picture. [check.py](../../tools/mac-apps/check.py)
moves the pointer and puts up windows for some minutes, so it is not for a Mac that
somebody works at.
