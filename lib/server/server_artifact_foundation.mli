(** The artifact foundation stylesheet for the shared-link view of a published
    HTML artifact.

    The Dashboard puts a stylesheet built from
    [dashboard/src/lib/artifact-foundation/] first in [<head>] when it previews
    an artifact. A shared link is read outside the Dashboard, so the server adds
    the same stylesheet here. The stored bytes never change. *)

val inject : string -> string
(** [inject html] is [html] with one [<style data-masc-artifact-foundation="v1">]
    element inserted after the doctype. It is [html] itself when the root
    element says [data-masc-foundation="off"].

    - ["on"] or ["theme"]: tokens, element rules and primitives. Light or dark
      follows the reader's [prefers-color-scheme].
    - Any other value, or none: fonts and primitives only, so the author's own
      colours stay. The Dashboard also themes a document whose CSS sets no
      colour; the server follows only the declared attribute.

    A [<style>] that comes before [<html>] is placed first in [<head>] by the
    HTML parser, which still applies the attributes of the author's [<html>]
    tag. So the result matches the Dashboard preview without writing the
    document out again. *)
