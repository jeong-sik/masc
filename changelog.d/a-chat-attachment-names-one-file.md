### Changed

- A chat request to a Keeper is refused when the `data` of an attachment is the
  address of a stored file other than the one its `id` names. The answer names
  the field. Before, masc used the file of the `id` and ignored the address.
