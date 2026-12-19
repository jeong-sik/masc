(** The Wi-Fi network a computer is on, read from the commands
    [_probe_wifi_ssid] of [bridge.py] ran for a [net_presence] watch
    ([parse_macos_wifi_ssid] and [parse_linux_wifi_ssid] of
    [detectors.py]). Each answers the SSID, never empty, or [None] when
    the output names none. Each takes the output as it came, read as
    UTF-8 with each invalid run replaced by U+FFFD
    ({!Signal_text.decode_replace}), as the bridge decoded it. Running the
    commands stays with the caller. *)

val of_macos : string -> string option
(** [ipconfig getsummary] output, or [networksetup -getairportnetwork]
    output, which the bridge first checked as {!of_networksetup} does.
    The first line that is [Current Wi-Fi Network:] and some text decides:
    the text stripped, or [None] when it is empty, [<redacted>] or starts
    with [You are not associated]. Before such a line, an [SSID :] line
    with text other than [<redacted>] answers its text. Whitespace is
    [str.isspace]'s ({!Signal_text.is_space}). *)

type airport =
  | Named of string  (** The SSID: the bridge asked nothing more. *)
  | Not_associated  (** No network: the bridge asked nothing more. *)
  | Unnamed
      (** The bridge then ran [ipconfig getsummary] and read its output
          with {!of_macos}. When [ipconfig] exited other than 0, the
          bridge raised [OSError]: the probe failed, which a caller
          reports as a failed probe, not as no network. *)

val of_networksetup : string -> airport
(** [networksetup -getairportnetwork] output, as [_probe_wifi_ssid] read
    it on macOS: [Not_associated] when the text holds
    [You are not associated] anywhere, whatever else it names; else the
    SSID {!of_macos} reads, or [Unnamed] when it reads none. *)

val of_nmcli : string -> string option
(** [nmcli -t -f active,ssid dev wifi] output: the first line whose
    stripped text starts with [yes:], the rest unescaped and stripped, or
    [None] when it is empty or no line is active.

    Differs from Python on purpose: [\\\\] is unescaped to [\\] as well as
    [\\:] to [:], as nmcli's terse mode escapes both. Python turned only
    [\\:] back, so an SSID with a backslash came out with two, and one
    ending in a backslash before a colon lost the colon's. *)

val of_iwgetid : string -> string option
(** [iwgetid -r] output: the text stripped, or [None] when that is
    empty. *)
