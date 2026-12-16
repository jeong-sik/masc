(* A receipt step reads the current receipt and writes the next one. One
   server process writes a workspace's walk receipts, and this mutex keeps the
   read and the write of one step from interleaving with another step, with a
   restart's take or with pruning. The claim also publishes with
   rename-noreplace, so two processes never both claim one key; the later
   steps rely on this mutex alone.

   It is an Eio mutex: the file calls inside it hand off to a system thread
   and let other fibers run. A Stdlib mutex held across that switch would
   block the domain that has to resume the holder. Outside an Eio loop it is
   safe only without contention: taking a free mutex performs no effect, but
   waiting for a held one suspends the caller, and only an Eio scheduler can
   do that. Plain code that calls the store one step at a time never waits.
   [use_ro] releases it when the body raises; every body here leaves the
   files in a state the next reader checks. *)

let mutex = Eio.Mutex.create ()

let with_store f = Eio.Mutex.use_ro mutex f
