/* The page beside the song: what its host said, who made it, their albums, and when it aired here before. */
(function () {
  "use strict";

  // The station may still be looking an artist up when the song starts.
  const ASK_AGAIN_MS = 30000;
  const READ_FIRST = ["story", "artist"];

  function create({ parts, words, fetchJson, picture, link }) {
    const { box, cover, title, performer, pages } = parts;
    // A page the listener folds or opens stays that way for the next song.
    const folded = new Map();
    // The pages open for this song, so a second read of it folds none of them.
    let opened = new Set();
    let shown = null;
    let again = null;

    const element = (tag, className, text) => {
      const el = document.createElement(tag);
      el.className = className;
      el.textContent = text ?? "";
      return el;
    };

    function page(name, heading, ...content) {
      const el = element("details", `notes-page notes-${name}`);
      el.append(element("summary", "", heading), ...content);
      return { name, el };
    }

    // The lists wait folded behind something to read. With nothing to read they open.
    function place(found) {
      const read = found.some(({ name }) => READ_FIRST.includes(name));
      for (const { name, el } of found) {
        const start = folded.has(name) ? !folded.get(name)
          : opened.has(name) || !read || READ_FIRST.includes(name);
        if (start) opened.add(name);
        el.open = start;
        // Opening it here fires toggle too. That is not the listener's choice.
        el.addEventListener("toggle", () => {
          if (folded.has(name) || el.open !== start) folded.set(name, !el.open);
        });
      }
      pages.replaceChildren(...found.map(({ el }) => el));
      box.hidden = !found.length;
    }

    function storyPage({ speaker, text }) {
      const quote = element("blockquote", "", text);
      return page("story", words.story, quote, element("p", "notes-by", speaker));
    }

    function artistPage({ name, about }) {
      const { photo } = about;
      const content = [element("p", "", about.text)];
      if (photo) {
        const figure = element("figure", "");
        const credit = element("figcaption", "");
        credit.append(link(photo.source, photo.credit));
        figure.append(picture(photo.url, name), credit);
        content.unshift(figure);
      }
      const source = element("p", "notes-by");
      source.append(link(about.source, words.source), ` · ${words.shortened(about.licence)}`);
      return page("artist", name, ...content, source);
    }

    function listPage(name, heading, rows) {
      const list = element("ul", "rows");
      list.append(...rows.map(([when, what]) => {
        const row = element("li", "");
        row.append(element("span", "notes-when", when), element("span", "", what));
        return row;
      }));
      return page(name, heading, list);
    }

    function draw(notes) {
      const { story, artist, plays } = notes;
      title.textContent = notes.title;
      performer.textContent = notes.performer;
      cover.replaceChildren(...[picture(notes.cover, notes.title, "song")].filter(Boolean));
      place([
        story && storyPage(story),
        artist?.about && artistPage(artist),
        artist?.albums.length && listPage("albums", words.albums(artist.albums.length),
          artist.albums.map((one) => [String(one.year), one.title])),
        plays.count && listPage("plays", words.plays(plays.count),
          plays.recent.map((one) => [words.day(one.started_at), one.title])),
      ].filter(Boolean));
    }

    async function read(segment, last) {
      let notes = null;
      try { notes = await fetchJson(`/notes/${segment}`); } catch (_) { /* The next song asks again. */ }
      if (shown !== segment) return;
      if (notes) draw(notes);
      // Only the first read replaces the last song's page. A failed second one leaves what is shown.
      else if (!last) box.hidden = true;
      if (!last && !notes?.artist) again = setTimeout(() => read(segment, true), ASK_AGAIN_MS);
    }

    return {
      // A song's id opens its page, which stays through the talk that follows. Null closes it.
      show(segment) {
        if (segment === shown) return;
        shown = segment;
        opened = new Set();
        clearTimeout(again);
        if (segment) read(segment, false);
        else box.hidden = true;
      },
    };
  }

  window.RadioNotes = { create };
})();
