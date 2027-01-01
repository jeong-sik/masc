(** The shared-link view of a page with charts.

    The stored page has the numbers of a chart in a table, and the reader of a
    shared link has no Dashboard to draw them. The answer is a fixed document
    whose only script is the chart drawing of the Dashboard. It takes the page
    from the [srcdoc] of a frame that runs no script, draws the charts and puts
    the page in its own place, so the page scrolls and prints as a page does.

    The policy admits that one script by its nonce. What the page brings along,
    [<script>], [on…] attributes and [javascript:] links, does not run. *)

type drawing
(** The chart drawing of the Dashboard build that this server serves. *)

val drawing : unit -> (drawing, string) result
(** Reads the file, so not on the main domain. [Error] says why the build
    does not give it; the page can then still be shown with its tables. *)

val respond : drawing:drawing -> title:string -> page:string -> Http_reqd.t -> unit
