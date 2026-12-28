### Fixed

- The OCaml radio picture handler checks expiry again after reading the image, so a delayed read cannot extend a picture's cache lifetime.
