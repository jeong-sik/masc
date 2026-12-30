### Fixed

- A listed Slack bot can now call a Keeper when its direct mention omits
  the writer's workspace. The Keeper checks the bot's Slack profile and
  the current Patchbay list before accepting a guest request. A temporary
  lookup failure leaves the event available for Slack to redeliver.
