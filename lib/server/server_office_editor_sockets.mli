(** The Excel editor's two ways in and out when its container has no network.

    An editor opens files that other people made, so its container reaches
    nothing: not the internet and no other port of this computer. What it needs
    passes through two Unix sockets in
    [dashboard.office_editor_socket_folder]:

    - [editor.sock], opened on the editor's side. masc listens at
      [dashboard.office_editor_url] and carries each connection there.
    - [masc.sock], opened here. Each connection is carried to masc's own
      listener, where the editor's host name decides what it may ask
      ({!Server_request_authority.Office_editor_host}).

    [assets/excel-editor/start.sh] holds the editor's half. *)

val start
  :  sw:Eio.Switch.t
  -> net:_ Eio.Net.t
  -> clock:_ Eio.Time.clock
  -> address:Ipaddr.t
  -> port:int
  -> unit
(** Opens both until [sw] ends, for the masc that listens at [address] and
    [port]. Without the setting it opens nothing. A way that does not open, or
    whose socket file is gone when it ends, is logged as an error and leaves
    [sw] as it is. *)
