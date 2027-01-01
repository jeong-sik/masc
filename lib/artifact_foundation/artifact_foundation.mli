(** The artifact foundation stylesheet for a published artifact that is opened
    outside the Dashboard: an HTML body as stored, or Markdown after it is
    rendered.

    The Dashboard puts a stylesheet built from
    [dashboard/src/lib/artifact-foundation/] first in [<head>] when it previews
    an artifact. A shared link, an export and the look that a Keeper takes at a
    page have no Dashboard around them, so they get the same stylesheet here.
    The stored bytes never change. *)

val inject : string -> string
(** [inject html] is [html] with one [<style data-masc-artifact-foundation="v1">]
    element inserted after the doctype. It is [html] itself when the root
    element says [data-masc-foundation="off"].

    - ["on"] or ["theme"]: tokens, element rules and primitives. Light or dark
      follows the reader's [prefers-color-scheme].
    - Any other value, or none: fonts and primitives only, so the author's own
      colours stay. The Dashboard also themes a document whose CSS sets no
      colour; the server follows only the declared attribute.

    The attribute is read from the [<html>] tag the parser opens first. An
    [<html>] tag that comes after other content ([<meta>], text) is merged into
    the root by browsers, but not by Markup, so its value is not seen here and
    the document is styled as [Plain].

    A [<style>] that comes before [<html>] is placed first in [<head>] by the
    HTML parser, which still applies the attributes of the author's [<html>]
    tag. The author's [<head>] tag is then ignored with its attributes, which
    the Dashboard preview keeps. Otherwise the result matches the preview
    without writing the document out again. *)

val may_have_charts : string -> bool
(** Whether the stored page takes the foundation and its text names
    [data-masc-chart]. Ask before {!inject}: the stylesheet it adds has rules
    for charts, so every page names them afterwards. The Dashboard preview draws the charts of such a page
    from their tables, and {!inject} leaves the tables. A page that only writes
    about charts is one of them too: whoever draws finds nothing to draw. *)
