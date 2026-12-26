### Upgrade notes

- Text saved over the prompts `keeper.paste_delivery.correction_inlined` and
  `keeper.paste_delivery.correction_unreadable` has no use any more; the
  server names it at every start until you delete it.

### Removed

- Keeper turns in a microVM or on a remote endpoint no longer look for
  pasted-text files, which the terminal stopped writing. The two prompts about
  a paste that could not be delivered are gone from Settings.
