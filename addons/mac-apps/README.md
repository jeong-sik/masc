# Mac Apps

Keepers see and use the apps of the Mac that masc runs on. One call does several
steps in a window, shows it in between and says what each step did. The app stays
behind whatever is in front, and the cursor of the person at the Mac does not
move. An install of masc on a Mac brings the package, and only the Keepers whose
settings turn it on get its tools.

The Korean guide says how to set it up and what to look out for:
[맥 앱 쓰기](../../docs/guides/mac-apps.md).

## Give it to a Keeper

An admin turns on `맥 앱 쓰기` in the settings of a Keeper, or writes into
`.masc/config/keepers/<name>.toml`:

```toml
[keeper.tools]
mac_apps = true
```

A Keeper that has an `allow` list there gets only what it names, so
`addon:mac_windows`, `addon:mac_look` and `addon:mac_run` go into it too.

No other Keeper has the tools or the Skill, in its turns or from the MCP server of
masc. The settings of a Keeper that a person has made for themselves do not have
the switch.

Every `mac_run` of such a Keeper is approved before it starts, whatever its own
approval settings say. The approval model reads it first, and a person decides what it
leaves open, or everything where the workspace asks a person each time. They read the
names of what the run presses, and not only its numbers. The MCP server of masc has
nobody to ask, so it gives `mac_windows` and `mac_look` and not `mac_run`.

masc brings the worker (`masc-addon-worker mac-apps`), which needs Apple Silicon and
macOS 26 or newer. On such a Mac an install, `masc init`, `masc setup` and
`masc carried-addon-setup` write `.masc/config/lane-addons/mac-apps.toml` when no
declaration names the package. `enabled = false` in that file stops the worker and
stays. One declaration is enough: two installations with the same tools are both
left out of what Keepers can call. So nothing is written while another declaration
cannot be read, and the command names that file.

macOS asks for two permissions, in **System Settings → Privacy & Security**:

| Permission | Without it |
| --- | --- |
| Accessibility | No elements, no menus, and no steps. |
| Screen & System Audio Recording | No pictures, and windows have no titles. |

macOS keeps them for the app that masc was started in, such as a terminal, and not
for masc. The add-on's card and `mac_windows` name that app. It has to be started
again after a permission has changed.

`arguments` of the declaration can hold three options. The last of several wins.

| Option | What it says |
| --- | --- |
| `--picture-edge` | The longest side of a picture, in pixels. |
| `--picture-patches` | How many squares of 28 pixels a picture has at most. |
| `--longest-run` | Seconds after which a run begins no further step and types no further letter. |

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

Such an event goes to whatever lies on top at that place. So before one goes out for an
element, the worker asks the app what is at the middle of it. Where that is something
else, such as a bar that a page scrolls below, it waits up to a second. Then the step
fails, says what lies there, and nothing is pressed.

A page knows exactly what is at a place. Other apps also tell of what they only draw over
something else: Chrome has a group without a name over its tabs, and Safari shows an
address as a text over the field for it. So outside of a page a text, a picture and a group
without a name count only when they offer to be pressed.

About a page, Chrome answers by what it knew and finds out for the next time. So it is
asked twice, and for longer when the Keeper knows of something else at that place. A page
that nothing shows of rests, and on a busy Mac it can go on for more than half a minute
with what it knew. Before the mouse presses an element there, the worker goes by the places
that the elements have, as in another space below. In a page with more of them than it can
read, it asks Chrome, too. That answer can be an old one, so what was not read and has come over
the element since then can get the press. Chrome tells only of the uppermost of its windows, so
nothing is pressed in such a page under another window of Chrome.

An app that is not in front leaves undone much of what a click does there. The first
press only takes the window to the keyboard, and a tool bar or a menu finds no window
to work on. So the worker tells the app that it is in front, with the event that macOS
sends for it, and one minute after the last run in it that it is not any more. Only the
app hears of it: what is in front on the screen stays there and gets the keys of the
person at the Mac. macOS 26 can put a window of the app over the one that somebody works
in, and after the step theirs is on top again. Whoever comes to the app after a run has the
keyboard in the window on top there. That is the same one as before the run, though on
macOS 26 it can be the one of the run.

An app in another space, such as one that fills the screen, is used there in the same way,
and the space that shows stays. Less can be known of it:

- macOS lists one window of such an app, the one that the app works in. A run makes the
  window that it is for that one, and does so again when another one has opened. A look at
  another window of the app shows it without its elements, and says so.
- macOS asks an app what is at a place only where its window shows. In another space the
  worker goes by the places that the elements of the window have. When something else is at
  the middle of an element, too, nobody says which of them is on top. Then the step fails
  and names both, and `front` does it. A press on an element fails, too, when not all of the
  window could be read. A place takes what comes to it, unless a sheet or a popover hangs
  there of which nothing was read. What is typed next goes in when the caret went with the
  press or stands at that place, and not when it stands at another one. Of an app that does
  not say where its caret is, the answer says so.
- An app can have a button off there that is on where its window shows. The tool bar of
  Safari comes on when the app takes itself for the one in front, so the worker tells it that
  before it takes a button for disabled. A panel for saving keeps its button off as long as
  it does not show. Then the step fails, and `front` does it.
- macOS takes no picture there of a window together with what hangs on it, such as a sheet,
  or the tool bar when the window fills the screen. So the worker takes one of each, and lays
  them over each other.

Somebody can work in another window of the same app. An app has the keyboard in one window at
a time, so what they type while the run goes on comes into the window of the run. A step can
bring a window up over theirs: a new one, one that was open already, or that in which a sheet
opens or closes. Or macOS goes to its space. After such a step their window is on top again,
in the space that they were in. While they only look on, another window than that of the run
can stay on top until the run is over: some close when they lose the keyboard, and the run can
go on there. One that comes up more than three seconds after a step is taken for theirs, unless
the run goes on in it. When they come back from another app, theirs is on top of it. Once they
close it, theirs is the one that they see next. When the run is over, or is called off, the
last window that they went to has the keyboard again, also when that is the one of the run. So
that is the case, too, when they are in another app by then, and come back later. Somebody who
opens the app again, as from a launcher, can find another window of it alone in front, as macOS
has it. That one stays, as after a click on it.

With `front` macOS goes to the space of the window. When the run is over, each display shows
again what it did, and the window that somebody was in has the keyboard. Somebody who has
gone on to another app by then, or to another window of theirs, stays there, and a step that
needs the front fails. macOS goes to a space only for a window in it. So a desktop on which
none is open does not come back, and the space of the run goes on showing.

While a field for a password has the keyboard in the app in front, macOS lets no other one
come there that asks for it itself. When a run with `front` leaves the keyboard in such a
field, the worker has macOS go back to the app that was there before, as if somebody had
chosen it. It does so only when nobody can be typing a password: the run has brought the app
up, the field holds something that is not all selected, neither macOS nor another app asks for
a password over it, and nobody has used the mouse or the keyboard meanwhile, be it from
another computer that shows this Mac. In any other case a password could go to the next app.
So this one stays in front, also when the run is over or somebody stops it, and a step that
needs the front for another app fails. Somebody who has used the mouse or the keyboard there
stays in it when they leave the field, too. When nobody has, and the field goes away within
seven seconds of the end of the run, the app that was there before comes back. A step fails,
too, while somebody is in a terminal with Secure Keyboard Entry on.

macOS can take half a second to tell of a key, and the worker does not wait for that when it
is stopped. Somebody who has left the field just before that can find the app that was there
before in front. macOS does not say either which app hides what is typed. When one in the back
has done so since before the run, the worker takes the app in front to ask for a password only
when it finds such a field there, which a terminal does not have.

An app can come to the front by itself, as with an alert, or when a link opens in the
browser. Then it goes back behind the one that was there. An app that somebody at the Mac
has gone to stays. macOS does not say which of the two it was, so the worker goes by
what it sees:

- When the app that the run uses has opened a window, or was asked to open something, in
  that step or up to three seconds before it, it came by itself.
- When another app has started since the run began, somebody wants it. A run in front can
  have started it with a step. Then somebody wants it when they have used the mouse or the
  keyboard since that run took the screen.
- Otherwise it goes by the mouse and the keyboard. When somebody clicked, used a shortcut
  or swiped to another space, in the step or up to three seconds before it, the app stays.
  When nobody did anything, it goes back. When somebody only typed, the app that the run
  uses goes back if the run has done something in the last three seconds, and any other app
  stays. So the browser stays in front when a link opens there while somebody works.

It is the same for another window of the same app that comes up over theirs. There a click or
a shortcut counts from a second before the last thing that the run did, and a shortcut only
until that window is there. What they use after that is for theirs, or takes them to another
app.

A step that waits counts as many short ones there. macOS tells of a key only at the end of
the half second that it was in, and the worker waits for that before it says that nobody
was there.

A shortcut goes to the key that has its letter on the keyboard that the Mac has at that
moment, whatever its language. A text says itself which letters it has.

A field takes a text as a whole, but for two kinds in pages. In the rich text of a page in
Chromium, as in the box for a message in Slack, a text that is put there does not reach
the page, so its button to send stays off. A field of a page in Safari takes none. There
the worker types, and a line break is Shift and Enter, because Enter alone sends the
message. While an input method is on, such as the Korean one, Safari hands a line break
to its page after the letters that follow it, so there the worker waits until each line
and each break shows.

Some other apps say that they take a text, and leave the field as it was. When neither the
caret nor the text has changed after three seconds, the step fails. The app could still put
the text in, and keys would write it a second time. The Keeper looks at the field, and the
next text goes in there key by key. A field that does not tell both gets only keys from the
start.

A fill fails, too, when the field still holds what it did before, holds nothing, or does not
say what it holds. What comes next would send that. When an app has made something else of
the text, as of a phone number that gets its dashes, the answer says so and the run goes on.

A field for a password shows a dot for each letter, and not which one it is. The answer says
so, and the run goes on when there are as many as there should be. One that was cut short is
not sent. When the new password has as many letters as the old one, a fill empties the field
first, and after keys the caret has to stand behind the text. Safari tells its page nothing of
a password that is put there as a whole, so the worker types it there.

Safari comes to the front when a field of its page gets the keyboard while something else in
the window has it, such as the address, or before the page has heard that its app is in front.
With a field for a password it would stay there. So in the back the worker gives the keyboard
to the page first, and then sets in the field what is selected there already, which takes the
keyboard to it and leaves Safari where it is. A frame in the page is a page of its own here,
and only one of them has the keyboard. A rich text in another one gets it only from a press,
and the worker does that with the mouse. It does not where the press would do something else,
as on a button over the text or in it, or on a combo box. Then Safari comes up for a moment.

Safari puts a text that comes as a whole where the caret is, whatever field the text was for.
So only a field that says itself that it has the keyboard gets one. A field can also be a part
of another text, as a block or the cell of a table is in an editor, and the editor would get
the text then. So the worker selects what such a field holds, or brings the caret into an
empty one, and types there once the field says that this is done. A line break in the text can
begin a new block behind that one, and the step says then that the field holds less.

A sheet gets all that is typed for the window that it hangs on. Safari can ask in one whether
to save a password, when the page that it was typed in goes. The worker puts the text into a
field of the page below as a whole then, and the page hears of it. A password and a field in
another text need keys, and in the back a rich text in another frame than the last field does
not say that the caret is in it. Those steps fail, and say to answer the sheet first. So does a
step with keys after a fill there, since they would go to the sheet.

After the keys for a page the worker compares the whole field with what it should hold. The
step fails when the field still holds what it did before, holds nothing, or no longer says
what it holds. A terminal in a page hands every key to its shell, and its field stays empty.
So does a field that makes nothing of its keys. The Keeper sees in the picture which of the
two it is, and the next run goes on from there. A page at rest draws nothing, and then the
answer says so.

An app that has just opened something can be busy with it, as a chat with a long history
is, and answers nobody in that time. A look, and the last one of a run, wait some seconds
for it before they take the picture. When no answer has come by then, they say so.

Chrome and an app built with Electron, such as Slack or VS Code, tell of a page only
to a screen reader that has made itself known. The worker does so once for every app
that a Keeper uses. The app
[waits two seconds](https://github.com/electron/electron/blob/main/shell/browser/mac/electron_application.mm)
before it begins, so the first look at such an app takes that much longer.

These apps let a page rest when macOS tells them that nothing of its window shows. The
page then draws nothing and does not scroll, and it tells of what has changed in it only
when somebody asks what is at a place there. macOS tells that to the app alone, and a
page can go on under a window of about its own size. So the worker takes a covered page
for one that may be at rest. It asks, chooses a shortcut from the menu bar, says of a
picture that it can be an old one, and turns the wheel by one point first to see whether
the page moves. A page that has not shown since the app was asked tells of nothing at
all. The Keeper hears that, and that one run with `front` is enough.

The worker reads the window that a Keeper names, and keeps nothing after it stops.

## Check it on macOS

The checks of a pull request run on Linux and play a Mac. This mode uses real apps
on machines of GitHub, one with macOS 26 and one with macOS 27, and compares what
reached them with what the worker said:

```sh
gh workflow run lane-addon-images.yml --ref <branch> -f mode=mac_apps
```

It keeps every answer and every picture. [check.py](../../tools/mac-apps/check.py)
moves the pointer and puts up windows for some minutes, so it is not for a Mac that
somebody works at.
