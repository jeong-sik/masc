### Added

- The iMessage connector also reads the texts (SMS, MMS, RCS) that an iPhone
  forwards to the Mac. A Keeper gets the texts of every number bound to it, and
  with the reply mode `source-chat` its answer goes back as a text. Before, a
  text from a bound number was dropped without a word.

### Upgrade notes

- If you bound a phone number to a Keeper, the texts that number sent after the
  last iMessage the connector read are handed over once after the upgrade.
  Unbind the number first if its texts must not reach the Keeper.
