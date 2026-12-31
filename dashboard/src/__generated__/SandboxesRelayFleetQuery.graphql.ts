/**
 * @generated SignedSource<<d70d9bf3005f8a513f0e2020f5e43203>>
 * @relayHash 9e06c644b8f7e0345d90e3c8eac5fef6
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 09ef4851890bfa00c6784e8a3105375f9ada50f2a951eb704a9d8794317e4ba1

import { ConcreteRequest } from 'relay-runtime';
export type KeeperCleanupOutcome = "DEFERRED" | "FAILED" | "NOT_RUNNING" | "RECLAIMED" | "%future added value";
export type KeeperCleanupStep = "GUEST_BUILDS" | "REMOTE_WORKSPACE" | "%future added value";
export type SandboxDispatchFailure = "LOCAL_TIMEOUT" | "REMOTE_TIMEOUT" | "SHIM_REFUSED" | "TRAILER_DISAGREEMENT" | "TRANSPORT_FAILED" | "%future added value";
export type SandboxGuestPresence = "ABSENT" | "PRESENT" | "PROBE_PENDING" | "RUNNING" | "STOPPED" | "UNAVAILABLE" | "%future added value";
export type SandboxNetworkMode = "INHERIT" | "NONE" | "POLICY" | "%future added value";
export type SandboxProbeKind = "ERROR" | "FRESH" | "STALE" | "WARMING" | "%future added value";
export type SandboxProcessStatus = "EXITED" | "SIGNALED" | "STOPPED" | "%future added value";
export type SandboxSshBindingState = "CATALOG_UNAVAILABLE" | "ENDPOINT_UNKNOWN" | "UNBOUND" | "%future added value";
export type SandboxSshChannel = "FIRECRACKER_DEFAULT" | "FIRECRACKER_POOL" | "SHELL" | "%future added value";
export type SandboxesRelayFleetQuery$variables = Record<PropertyKey, never>;
export type SandboxesRelayFleetQuery$data = {
  readonly keeperCleanup: {
    readonly pass: {
      readonly noStep: number;
      readonly notTheOperators: number;
      readonly owners: number;
      readonly scheduled: number;
      readonly startedAt: number;
      readonly steps: ReadonlyArray<{
        readonly enabled: boolean;
        readonly selected: number;
        readonly step: KeeperCleanupStep;
      }>;
      readonly stillRunning: ReadonlyArray<string>;
      readonly switchedOff: number;
      readonly unreadable: ReadonlyArray<{
        readonly keeper: string;
        readonly reason: string;
      }>;
      readonly withoutMeta: number;
    } | null | undefined;
    readonly results: ReadonlyArray<{
      readonly availableBytes: string | null | undefined;
      readonly finishedAt: number;
      readonly freedBytes: string | null | undefined;
      readonly keeper: string;
      readonly kept: number | null | undefined;
      readonly needsLook: boolean;
      readonly notRemoved: number | null | undefined;
      readonly outcome: KeeperCleanupOutcome;
      readonly reason: string | null | undefined;
      readonly reclaimedAt: number | null | undefined;
      readonly removed: number | null | undefined;
      readonly step: KeeperCleanupStep;
    }>;
  };
  readonly sandboxes: {
    readonly __typename: "SandboxFleetPending";
    readonly pending: boolean;
  } | {
    readonly __typename: "SandboxFleetSnapshot";
    readonly dockerKeepers: ReadonlyArray<{
      readonly keeper: string;
      readonly networkMode: SandboxNetworkMode;
    }>;
    readonly hostStorageJson: string | null | undefined;
    readonly microvmGuests: ReadonlyArray<{
      readonly agentSocket: {
        readonly __typename: "SandboxSocketAbsent";
        readonly pathBasename: string;
      } | {
        readonly __typename: "SandboxSocketNonSocket";
        readonly fileKind: string;
      } | {
        readonly __typename: "SandboxSocketPresent";
        readonly pathBasename: string;
      } | {
        readonly __typename: "SandboxSocketUnreadable";
        readonly unreadable: boolean;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly backend: string;
      readonly guestName: string;
      readonly guestSize: {
        readonly cpus: number | null | undefined;
        readonly memoryMib: number | null | undefined;
      };
      readonly keeper: string;
      readonly networkMode: SandboxNetworkMode;
      readonly presence: SandboxGuestPresence;
      readonly shimParity: {
        readonly __typename: "SandboxShimMatched";
        readonly buildIdentity: string;
      } | {
        readonly __typename: "SandboxShimMismatch";
        readonly serverIdentity: string | null | undefined;
        readonly shimIdentity: string;
      } | {
        readonly __typename: "SandboxShimUnavailable";
        readonly detail: string;
      } | {
        readonly __typename: "SandboxShimUndeclared";
        readonly undeclared: boolean;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    }>;
    readonly probeState: {
      readonly error: string | null | undefined;
      readonly kind: SandboxProbeKind;
      readonly measuredAtUnix: number | null | undefined;
    };
    readonly shimParity: {
      readonly __typename: "SandboxShimMatched";
      readonly buildIdentity: string;
    } | {
      readonly __typename: "SandboxShimMismatch";
      readonly serverIdentity: string | null | undefined;
      readonly shimIdentity: string;
    } | {
      readonly __typename: "SandboxShimUnavailable";
      readonly detail: string;
    } | {
      readonly __typename: "SandboxShimUndeclared";
      readonly undeclared: boolean;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly sshPools: ReadonlyArray<{
      readonly channel: SandboxSshChannel;
      readonly host: string;
      readonly keeperSessions: ReadonlyArray<{
        readonly keeper: string;
        readonly lastDispatch: {
          readonly __typename: "SandboxDispatchFailed";
          readonly atUnix: number;
          readonly failure: SandboxDispatchFailure;
        } | {
          readonly __typename: "SandboxPayloadFinished";
          readonly atUnix: number;
          readonly code: number | null | undefined;
          readonly processStatus: SandboxProcessStatus;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        } | null | undefined;
      }>;
      readonly maxSessions: number;
      readonly note: string | null | undefined;
      readonly poolName: string;
      readonly port: number;
      readonly reachability: {
        readonly __typename: "SandboxSshProbePending";
        readonly pending: boolean;
      } | {
        readonly __typename: "SandboxSshReachable";
        readonly rttMs: number;
      } | {
        readonly __typename: "SandboxSshUnreachable";
        readonly detail: string;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly remoteRoot: string;
      readonly shimProbe: {
        readonly __typename: "SandboxShimProbeAnswered";
        readonly observedAtUnix: number;
        readonly shimParity: {
          readonly __typename: "SandboxShimMatched";
          readonly buildIdentity: string;
        } | {
          readonly __typename: "SandboxShimMismatch";
          readonly serverIdentity: string | null | undefined;
          readonly shimIdentity: string;
        } | {
          readonly __typename: "SandboxShimUnavailable";
          readonly detail: string;
        } | {
          readonly __typename: "SandboxShimUndeclared";
          readonly undeclared: boolean;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
      } | {
        readonly __typename: "SandboxShimProbeFailed";
        readonly detail: string;
      } | {
        readonly __typename: "SandboxShimProbeNotAsked";
        readonly notAsked: boolean;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly unixUser: string;
    }>;
    readonly sshShimsNotPlaced: ReadonlyArray<{
      readonly folder: string;
      readonly reason: string;
    }>;
    readonly sshUnboundKeepers: ReadonlyArray<{
      readonly bindingState: SandboxSshBindingState;
      readonly keeper: string;
      readonly remoteEndpoint: string | null | undefined;
    }>;
    readonly unobservedReasons: ReadonlyArray<{
      readonly reason: string;
      readonly scope: string;
    }>;
    readonly volumeGcReportJson: string | null | undefined;
  } | {
    readonly __typename: "SandboxFleetUnavailable";
    readonly message: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type SandboxesRelayFleetQuery = {
  response: SandboxesRelayFleetQuery$data;
  variables: SandboxesRelayFleetQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "pending",
    "storageKey": null
  }
],
v2 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v3 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "shimParity",
  "plural": false,
  "selections": [
    (v0/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "buildIdentity",
          "storageKey": null
        }
      ],
      "type": "SandboxShimMatched",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "shimIdentity",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "serverIdentity",
          "storageKey": null
        }
      ],
      "type": "SandboxShimMismatch",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "undeclared",
          "storageKey": null
        }
      ],
      "type": "SandboxShimUndeclared",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v2/*:: as any*/),
      "type": "SandboxShimUnavailable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeper",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "networkMode",
  "storageKey": null
},
v6 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "pathBasename",
    "storageKey": null
  }
],
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "atUnix",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "step",
  "storageKey": null
},
v10 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "sandboxes",
    "plural": false,
    "selections": [
      (v0/*:: as any*/),
      {
        "kind": "InlineFragment",
        "selections": (v1/*:: as any*/),
        "type": "SandboxFleetPending",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "message",
            "storageKey": null
          }
        ],
        "type": "SandboxFleetUnavailable",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "SandboxProbeState",
            "kind": "LinkedField",
            "name": "probeState",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "kind",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "measuredAtUnix",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "error",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          (v3/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "SandboxMicrovmGuest",
            "kind": "LinkedField",
            "name": "microvmGuests",
            "plural": true,
            "selections": [
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "guestName",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "presence",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "backend",
                "storageKey": null
              },
              (v5/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "SandboxGuestSize",
                "kind": "LinkedField",
                "name": "guestSize",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "cpus",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "memoryMib",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "agentSocket",
                "plural": false,
                "selections": [
                  (v0/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": (v6/*:: as any*/),
                    "type": "SandboxSocketPresent",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v6/*:: as any*/),
                    "type": "SandboxSocketAbsent",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "fileKind",
                        "storageKey": null
                      }
                    ],
                    "type": "SandboxSocketNonSocket",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "unreadable",
                        "storageKey": null
                      }
                    ],
                    "type": "SandboxSocketUnreadable",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              },
              (v3/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "SandboxSshPool",
            "kind": "LinkedField",
            "name": "sshPools",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "poolName",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "channel",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "host",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "port",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "unixUser",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "remoteRoot",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "note",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "maxSessions",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "reachability",
                "plural": false,
                "selections": [
                  (v0/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": (v1/*:: as any*/),
                    "type": "SandboxSshProbePending",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "rttMs",
                        "storageKey": null
                      }
                    ],
                    "type": "SandboxSshReachable",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v2/*:: as any*/),
                    "type": "SandboxSshUnreachable",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": null,
                "kind": "LinkedField",
                "name": "shimProbe",
                "plural": false,
                "selections": [
                  (v0/*:: as any*/),
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "observedAtUnix",
                        "storageKey": null
                      },
                      (v3/*:: as any*/)
                    ],
                    "type": "SandboxShimProbeAnswered",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": (v2/*:: as any*/),
                    "type": "SandboxShimProbeFailed",
                    "abstractKey": null
                  },
                  {
                    "kind": "InlineFragment",
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "notAsked",
                        "storageKey": null
                      }
                    ],
                    "type": "SandboxShimProbeNotAsked",
                    "abstractKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "SandboxSshKeeperSession",
                "kind": "LinkedField",
                "name": "keeperSessions",
                "plural": true,
                "selections": [
                  (v4/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "lastDispatch",
                    "plural": false,
                    "selections": [
                      (v0/*:: as any*/),
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          (v7/*:: as any*/),
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "processStatus",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "code",
                            "storageKey": null
                          }
                        ],
                        "type": "SandboxPayloadFinished",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          (v7/*:: as any*/),
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "failure",
                            "storageKey": null
                          }
                        ],
                        "type": "SandboxDispatchFailed",
                        "abstractKey": null
                      }
                    ],
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "SandboxSshShimNotPlaced",
            "kind": "LinkedField",
            "name": "sshShimsNotPlaced",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "folder",
                "storageKey": null
              },
              (v8/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "SandboxSshUnboundKeeper",
            "kind": "LinkedField",
            "name": "sshUnboundKeepers",
            "plural": true,
            "selections": [
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "bindingState",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "remoteEndpoint",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "SandboxDockerKeeper",
            "kind": "LinkedField",
            "name": "dockerKeepers",
            "plural": true,
            "selections": [
              (v4/*:: as any*/),
              (v5/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "volumeGcReportJson",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "hostStorageJson",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "SandboxUnobservedReason",
            "kind": "LinkedField",
            "name": "unobservedReasons",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "scope",
                "storageKey": null
              },
              (v8/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "type": "SandboxFleetSnapshot",
        "abstractKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "KeeperCleanup",
    "kind": "LinkedField",
    "name": "keeperCleanup",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperCleanupPass",
        "kind": "LinkedField",
        "name": "pass",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "startedAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "owners",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "scheduled",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "notTheOperators",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "noStep",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "switchedOff",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "withoutMeta",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "stillRunning",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperCleanupUnreadable",
            "kind": "LinkedField",
            "name": "unreadable",
            "plural": true,
            "selections": [
              (v4/*:: as any*/),
              (v8/*:: as any*/)
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperCleanupStepPass",
            "kind": "LinkedField",
            "name": "steps",
            "plural": true,
            "selections": [
              (v9/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "enabled",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "selected",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperCleanupResult",
        "kind": "LinkedField",
        "name": "results",
        "plural": true,
        "selections": [
          (v4/*:: as any*/),
          (v9/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "outcome",
            "storageKey": null
          },
          (v8/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "needsLook",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "removed",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "notRemoved",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "kept",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "freedBytes",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "availableBytes",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "finishedAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reclaimedAt",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "SandboxesRelayFleetQuery",
    "selections": (v10/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "SandboxesRelayFleetQuery",
    "selections": (v10/*:: as any*/)
  },
  "params": {
    "cacheID": "9e06c644b8f7e0345d90e3c8eac5fef6",
    "id": "09ef4851890bfa00c6784e8a3105375f9ada50f2a951eb704a9d8794317e4ba1",
    "metadata": {},
    "name": "SandboxesRelayFleetQuery",
    "operationKind": "query",
    "text": "query SandboxesRelayFleetQuery {\n  sandboxes {\n    __typename\n    ... on SandboxFleetPending {\n      pending\n    }\n    ... on SandboxFleetUnavailable {\n      message\n    }\n    ... on SandboxFleetSnapshot {\n      probeState {\n        kind\n        measuredAtUnix\n        error\n      }\n      shimParity {\n        __typename\n        ... on SandboxShimMatched {\n          buildIdentity\n        }\n        ... on SandboxShimMismatch {\n          shimIdentity\n          serverIdentity\n        }\n        ... on SandboxShimUndeclared {\n          undeclared\n        }\n        ... on SandboxShimUnavailable {\n          detail\n        }\n      }\n      microvmGuests {\n        keeper\n        guestName\n        presence\n        backend\n        networkMode\n        guestSize {\n          cpus\n          memoryMib\n        }\n        agentSocket {\n          __typename\n          ... on SandboxSocketPresent {\n            pathBasename\n          }\n          ... on SandboxSocketAbsent {\n            pathBasename\n          }\n          ... on SandboxSocketNonSocket {\n            fileKind\n          }\n          ... on SandboxSocketUnreadable {\n            unreadable\n          }\n        }\n        shimParity {\n          __typename\n          ... on SandboxShimMatched {\n            buildIdentity\n          }\n          ... on SandboxShimMismatch {\n            shimIdentity\n            serverIdentity\n          }\n          ... on SandboxShimUndeclared {\n            undeclared\n          }\n          ... on SandboxShimUnavailable {\n            detail\n          }\n        }\n      }\n      sshPools {\n        poolName\n        channel\n        host\n        port\n        unixUser\n        remoteRoot\n        note\n        maxSessions\n        reachability {\n          __typename\n          ... on SandboxSshProbePending {\n            pending\n          }\n          ... on SandboxSshReachable {\n            rttMs\n          }\n          ... on SandboxSshUnreachable {\n            detail\n          }\n        }\n        shimProbe {\n          __typename\n          ... on SandboxShimProbeAnswered {\n            observedAtUnix\n            shimParity {\n              __typename\n              ... on SandboxShimMatched {\n                buildIdentity\n              }\n              ... on SandboxShimMismatch {\n                shimIdentity\n                serverIdentity\n              }\n              ... on SandboxShimUndeclared {\n                undeclared\n              }\n              ... on SandboxShimUnavailable {\n                detail\n              }\n            }\n          }\n          ... on SandboxShimProbeFailed {\n            detail\n          }\n          ... on SandboxShimProbeNotAsked {\n            notAsked\n          }\n        }\n        keeperSessions {\n          keeper\n          lastDispatch {\n            __typename\n            ... on SandboxPayloadFinished {\n              atUnix\n              processStatus\n              code\n            }\n            ... on SandboxDispatchFailed {\n              atUnix\n              failure\n            }\n          }\n        }\n      }\n      sshShimsNotPlaced {\n        folder\n        reason\n      }\n      sshUnboundKeepers {\n        keeper\n        bindingState\n        remoteEndpoint\n      }\n      dockerKeepers {\n        keeper\n        networkMode\n      }\n      volumeGcReportJson\n      hostStorageJson\n      unobservedReasons {\n        scope\n        reason\n      }\n    }\n  }\n  keeperCleanup {\n    pass {\n      startedAt\n      owners\n      scheduled\n      notTheOperators\n      noStep\n      switchedOff\n      withoutMeta\n      stillRunning\n      unreadable {\n        keeper\n        reason\n      }\n      steps {\n        step\n        enabled\n        selected\n      }\n    }\n    results {\n      keeper\n      step\n      outcome\n      reason\n      needsLook\n      removed\n      notRemoved\n      kept\n      freedBytes\n      availableBytes\n      finishedAt\n      reclaimedAt\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "cdfe6311888518beab6ae5589371d233";

export default node;
