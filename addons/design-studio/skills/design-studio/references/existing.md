# A change of something that exists begins with that thing

People know the screen that they use. They see at once when whoever drew the new one never saw it, and then they take
none of the drafts. So the first draft shows the thing as it is, and the others are edits of it.

## Where to get it

| What there is | What to do |
|---|---|
| A screen that runs, here or at an address | Take it as it stands: see below |
| A page as a file in your workspace | `keeper_artifact_transfer` with `export` gives you its `artifact`, and `design_import` with `"from": "page"` takes that. Its styles have to stand in it |
| A repository | Style sheets, tokens and themes give a foundation: `from` is `css`, `tokens`, `tailwind` or `design.md`. How its parts lie on a screen only the screen shows: find out where it runs |
| A screenshot | Draw after it, and say so in `note` and to the person. Ask for the address all the same |
| None of these | Say so before you draw, and say what you need: an address, a sign-in or a screenshot. A page itself cannot be attached to a chat. Draw unseen only if the person wants that |

## Take a screen that runs

1. Open it in a browser space of your own: `BrowserAct` with `open_space` and `open_tab`. A sign-in or a captcha is a
   step for the person: `hand_off`, and `take_over` once they say that they are done. Never ask for a password.
2. `BrowserInteract` with `set_viewport`, 1440 by 900 or 390 by 844. Bring the screen to the state that is to
   change, such as the open menu or the full list, and wait until nothing on it loads or moves.
3. Look at it: `BrowserRead` with `mode` `screenshot`.
   - If it shows real people, their names, messages or numbers, do not take it. Have it shown with test data first.
   - If a list on it has no rows, look whether a filter, a search, a tab or a date leaves everything out, and change that
     until there are as many as on an ordinary day. Without rows a list looks the same in every draft, and nobody can
     say which one reads better. If none come, ask the person for the screen with rows in it, or for a screenshot of
     that. Do not make rows up, neither in the draft nor in the app itself.
4. Read `scripts/take-page.js` of this skill, and send all of it as the `source` of one step, word for word:
   `"action": "workflow", "maxChars": 1, "steps": [{"method": "evaluate", "source": "..."}]`, with `clientId`, `tabId` and
   `expectedUrl`. It saves the page as it stands now, with its styles, its pictures and what is typed into its fields.
   It sends nothing anywhere, and leaves out what stands in fields for passwords. Read `about`: it names what is missing.
5. `BrowserRead` with `mode` `downloads`. The row of `page-1440.html` has a `sha256` under `artifact`. If it is still
   `pending`, read once more.
6. `design_import` with `"from": "page"`, that `sha256` as `artifact`, and as `frames` the width at which you took it:
   `["1440"]`. masc hands the file over: do not write it out.

## When something is in the way

| What happens | What to do |
|---|---|
| `design_import` says that the file is too large | Write `room = 0` for `room = 400000` in the script. Grey fields then stand for the pictures. For those that matter send the files in `pictures`, and write `asset:NAME` there |
| A part is missing or grey, and it matters | `about` says why: another origin, a frame, a shadow root, too large. What stood beside a shadow root may have moved, since what it drew is gone. A list that was scrolled begins at its top again. Draw such parts after the screenshot |
| `about` counts names with their value of now in place | Those lines keep the colours of the theme that you took. Look at the import in the other theme too, and mend what stands out |
| `about` names a font file, or letters look different | Font files stay behind. The families of Google Fonts, Pretendard, SUIT and a few others come by their names all the same: `references/hangul.md` says which. For any other, such as that of a brand, the next family of its list draws until you give its file: `design_draw` with `from` that draft and `fonts`. If there is no file, write the nearest family that comes by its name into the foundation |
| At the other width it looks wrong | A script lays it out for one width. Take it at each width, as a design of its own |
| You change the space between the rows of a list, and none of them moves | A script gave each row a place of its own, and it stands there still: `position: absolute` with a `translateY`. Change those places, or put the rows into a plain list |

## Then

- Hold the picture of the import against the screenshot before you change anything. What differs there is not the
  person's screen, and you would be asked about it.
- Go on with `design_edit`. What nobody asked you to change stays as it is.
- For another colour or another size of letters, find the thing in `design_read` with `"what": "outline"`. Its line has
  the name that it wears: `e106 button … on button-primary-bg "+ 새 예약"`. What most words wear stands in the second line
  of the outline. Then change the line of that name in the foundation. Do not choose a name for how it sounds:
  `theme-accent` can be the colour of the logo alone.
- Put the first draft beside the new ones in `design_show`, so that the person sees what they would give up. Say in your
  message which one is the screen of today.
