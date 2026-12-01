let append_bytes path bytes =
  Out_channel.with_open_gen
    [ Open_wronly; Open_append; Open_creat; Open_binary ]
    0o600
    path
    (fun channel -> output_string channel bytes)
