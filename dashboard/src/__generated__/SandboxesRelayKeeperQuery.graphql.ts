/**
 * @generated SignedSource<<948f06b13b7b91d90272183d86633799>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type SandboxBootChange = "CHANGED" | "FIRST" | "UNCHANGED" | "UNREPORTED" | "%future added value";
export type SandboxDispatchFailure = "LOCAL_TIMEOUT" | "REMOTE_TIMEOUT" | "SHIM_REFUSED" | "TRAILER_DISAGREEMENT" | "TRANSPORT_FAILED" | "%future added value";
export type SandboxGuestPresence = "ABSENT" | "PRESENT" | "PROBE_PENDING" | "RUNNING" | "STOPPED" | "UNAVAILABLE" | "%future added value";
export type SandboxNetworkMode = "INHERIT" | "NONE" | "POLICY" | "%future added value";
export type SandboxProbeKind = "ERROR" | "FRESH" | "STALE" | "WARMING" | "%future added value";
export type SandboxProcessStatus = "EXITED" | "SIGNALED" | "STOPPED" | "%future added value";
export type SandboxSshBindingState = "CATALOG_UNAVAILABLE" | "ENDPOINT_UNKNOWN" | "UNBOUND" | "%future added value";
export type SandboxesRelayKeeperQuery$variables = {
  keeper: string;
};
export type SandboxesRelayKeeperQuery$data = {
  readonly keeperSandbox: {
    readonly __typename: "KeeperSandboxFound";
    readonly keeper: string;
    readonly probeState: {
      readonly error: string | null | undefined;
      readonly kind: SandboxProbeKind;
      readonly measuredAtUnix: number | null | undefined;
    } | null | undefined;
    readonly sandbox: {
      readonly __typename: "SandboxDockerKeeper";
      readonly backend: string;
      readonly keeper: string;
      readonly networkMode: SandboxNetworkMode;
      readonly toolMetrics24h: {
        readonly calls: number;
        readonly deferred: number;
        readonly failureClasses: {
          readonly dependencyUnavailable: number;
          readonly operatorCancelled: number;
          readonly policyRejection: number;
          readonly runtimeFailure: number;
          readonly workflowRejection: number;
        };
        readonly failureUnclassified: number;
        readonly failures: number;
        readonly maxMs: number | null | undefined;
        readonly p50Ms: number | null | undefined;
        readonly p95Ms: number | null | undefined;
      };
    } | {
      readonly __typename: "SandboxMicrovmGuest";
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
      readonly toolMetrics24h: {
        readonly calls: number;
        readonly deferred: number;
        readonly failureClasses: {
          readonly dependencyUnavailable: number;
          readonly operatorCancelled: number;
          readonly policyRejection: number;
          readonly runtimeFailure: number;
          readonly workflowRejection: number;
        };
        readonly failureUnclassified: number;
        readonly failures: number;
        readonly maxMs: number | null | undefined;
        readonly p50Ms: number | null | undefined;
        readonly p95Ms: number | null | undefined;
      };
      readonly volume: {
        readonly __typename: "SandboxWorkVolumeDeclared";
        readonly name: string;
      } | {
        readonly __typename: "SandboxWorkVolumeInvalid";
        readonly detail: string;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    } | {
      readonly __typename: "SandboxSshBoundKeeper";
      readonly backend: string;
      readonly keeper: string;
      readonly pool: {
        readonly activeSessions: number | null | undefined;
        readonly host: string;
        readonly maxSessions: number;
        readonly note: string | null | undefined;
        readonly poolName: string;
        readonly port: number;
        readonly privateHome: boolean;
        readonly reachability: {
          readonly __typename: "SandboxSshProbePending";
          readonly pending: boolean;
        } | {
          readonly __typename: "SandboxSshReachable";
          readonly measuredAtUnix: number;
          readonly rttMs: number;
        } | {
          readonly __typename: "SandboxSshUnreachable";
          readonly detail: string;
          readonly measuredAtUnix: number;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly remoteRoot: string;
        readonly shimProbe: {
          readonly __typename: "SandboxShimProbeAnswered";
          readonly bootChange: SandboxBootChange;
          readonly capabilities: ReadonlyArray<string>;
          readonly observedAtUnix: number;
          readonly protocolMajor: number;
          readonly release: string | null | undefined;
        } | {
          readonly __typename: "SandboxShimProbeFailed";
          readonly atUnix: number;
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
      };
      readonly session: {
        readonly keeper: string;
        readonly lastDispatch: {
          readonly __typename: "SandboxDispatchFailed";
          readonly atUnix: number;
          readonly detail: string;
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
        readonly toolMetrics24h: {
          readonly calls: number;
          readonly deferred: number;
          readonly failureClasses: {
            readonly dependencyUnavailable: number;
            readonly operatorCancelled: number;
            readonly policyRejection: number;
            readonly runtimeFailure: number;
            readonly workflowRejection: number;
          };
          readonly failureUnclassified: number;
          readonly failures: number;
          readonly maxMs: number | null | undefined;
          readonly p50Ms: number | null | undefined;
          readonly p95Ms: number | null | undefined;
        };
      };
    } | {
      readonly __typename: "SandboxSshUnboundKeeper";
      readonly backend: string;
      readonly bindingState: SandboxSshBindingState;
      readonly keeper: string;
      readonly remoteEndpoint: string | null | undefined;
      readonly toolMetrics24h: {
        readonly calls: number;
        readonly deferred: number;
        readonly failureClasses: {
          readonly dependencyUnavailable: number;
          readonly operatorCancelled: number;
          readonly policyRejection: number;
          readonly runtimeFailure: number;
          readonly workflowRejection: number;
        };
        readonly failureUnclassified: number;
        readonly failures: number;
        readonly maxMs: number | null | undefined;
        readonly p50Ms: number | null | undefined;
        readonly p95Ms: number | null | undefined;
      };
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  } | {
    readonly __typename: "KeeperSandboxInvalidName";
    readonly message: string;
  } | {
    readonly __typename: "KeeperSandboxNotFound";
    readonly message: string;
  } | {
    readonly __typename: "KeeperSandboxPending";
    readonly message: string;
  } | {
    readonly __typename: "KeeperSandboxUnavailable";
    readonly message: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type SandboxesRelayKeeperQuery = {
  response: SandboxesRelayKeeperQuery$data;
  variables: SandboxesRelayKeeperQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
],
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeper",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "measuredAtUnix",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "backend",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "networkMode",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v8 = [
  (v7/*:: as any*/)
],
v9 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "pathBasename",
    "storageKey": null
  }
],
v10 = {
  "alias": null,
  "args": null,
  "concreteType": "SandboxToolMetrics24h",
  "kind": "LinkedField",
  "name": "toolMetrics24h",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "calls",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "deferred",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "failures",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "failureUnclassified",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "p50Ms",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "p95Ms",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "maxMs",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "SandboxToolFailureClasses",
      "kind": "LinkedField",
      "name": "failureClasses",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "dependencyUnavailable",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "runtimeFailure",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "policyRejection",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "workflowRejection",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "operatorCancelled",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
},
v11 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "atUnix",
  "storageKey": null
},
v12 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "keeperSandbox",
    "plural": false,
    "selections": [
      (v1/*:: as any*/),
      {
        "kind": "InlineFragment",
        "selections": (v2/*:: as any*/),
        "type": "KeeperSandboxPending",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v2/*:: as any*/),
        "type": "KeeperSandboxNotFound",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v2/*:: as any*/),
        "type": "KeeperSandboxInvalidName",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": (v2/*:: as any*/),
        "type": "KeeperSandboxUnavailable",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v3/*:: as any*/),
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
              (v4/*:: as any*/),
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
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "sandbox",
            "plural": false,
            "selections": [
              (v1/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": [
                  (v3/*:: as any*/),
                  (v5/*:: as any*/),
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
                  (v6/*:: as any*/),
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
                    "name": "volume",
                    "plural": false,
                    "selections": [
                      (v1/*:: as any*/),
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "name",
                            "storageKey": null
                          }
                        ],
                        "type": "SandboxWorkVolumeDeclared",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": (v8/*:: as any*/),
                        "type": "SandboxWorkVolumeInvalid",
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
                    "name": "agentSocket",
                    "plural": false,
                    "selections": [
                      (v1/*:: as any*/),
                      {
                        "kind": "InlineFragment",
                        "selections": (v9/*:: as any*/),
                        "type": "SandboxSocketPresent",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": (v9/*:: as any*/),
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
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": null,
                    "kind": "LinkedField",
                    "name": "shimParity",
                    "plural": false,
                    "selections": [
                      (v1/*:: as any*/),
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
                        "selections": (v8/*:: as any*/),
                        "type": "SandboxShimUnavailable",
                        "abstractKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  (v10/*:: as any*/)
                ],
                "type": "SandboxMicrovmGuest",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v3/*:: as any*/),
                  (v5/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "SandboxSshPool",
                    "kind": "LinkedField",
                    "name": "pool",
                    "plural": false,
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
                        "name": "privateHome",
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
                        "kind": "ScalarField",
                        "name": "activeSessions",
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
                          (v1/*:: as any*/),
                          {
                            "kind": "InlineFragment",
                            "selections": [
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "pending",
                                "storageKey": null
                              }
                            ],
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
                              },
                              (v4/*:: as any*/)
                            ],
                            "type": "SandboxSshReachable",
                            "abstractKey": null
                          },
                          {
                            "kind": "InlineFragment",
                            "selections": [
                              (v7/*:: as any*/),
                              (v4/*:: as any*/)
                            ],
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
                          (v1/*:: as any*/),
                          {
                            "kind": "InlineFragment",
                            "selections": [
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "protocolMajor",
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "release",
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "capabilities",
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "observedAtUnix",
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "bootChange",
                                "storageKey": null
                              }
                            ],
                            "type": "SandboxShimProbeAnswered",
                            "abstractKey": null
                          },
                          {
                            "kind": "InlineFragment",
                            "selections": [
                              (v11/*:: as any*/),
                              (v7/*:: as any*/)
                            ],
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
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "SandboxSshKeeperSession",
                    "kind": "LinkedField",
                    "name": "session",
                    "plural": false,
                    "selections": [
                      (v3/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": null,
                        "kind": "LinkedField",
                        "name": "lastDispatch",
                        "plural": false,
                        "selections": [
                          (v1/*:: as any*/),
                          {
                            "kind": "InlineFragment",
                            "selections": [
                              (v11/*:: as any*/),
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
                              (v11/*:: as any*/),
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "failure",
                                "storageKey": null
                              },
                              (v7/*:: as any*/)
                            ],
                            "type": "SandboxDispatchFailed",
                            "abstractKey": null
                          }
                        ],
                        "storageKey": null
                      },
                      (v10/*:: as any*/)
                    ],
                    "storageKey": null
                  }
                ],
                "type": "SandboxSshBoundKeeper",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v3/*:: as any*/),
                  (v5/*:: as any*/),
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
                  },
                  (v10/*:: as any*/)
                ],
                "type": "SandboxSshUnboundKeeper",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v3/*:: as any*/),
                  (v5/*:: as any*/),
                  (v6/*:: as any*/),
                  (v10/*:: as any*/)
                ],
                "type": "SandboxDockerKeeper",
                "abstractKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "KeeperSandboxFound",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "SandboxesRelayKeeperQuery",
    "selections": (v12/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "SandboxesRelayKeeperQuery",
    "selections": (v12/*:: as any*/)
  },
  "params": {
    "cacheID": "64581fd8eb38bf21f66fa26e78f2b076",
    "id": null,
    "metadata": {},
    "name": "SandboxesRelayKeeperQuery",
    "operationKind": "query",
    "text": "query SandboxesRelayKeeperQuery(\n  $keeper: String!\n) {\n  keeperSandbox(keeper: $keeper) {\n    __typename\n    ... on KeeperSandboxPending {\n      message\n    }\n    ... on KeeperSandboxNotFound {\n      message\n    }\n    ... on KeeperSandboxInvalidName {\n      message\n    }\n    ... on KeeperSandboxUnavailable {\n      message\n    }\n    ... on KeeperSandboxFound {\n      keeper\n      probeState {\n        kind\n        measuredAtUnix\n        error\n      }\n      sandbox {\n        __typename\n        ... on SandboxMicrovmGuest {\n          keeper\n          backend\n          guestName\n          presence\n          networkMode\n          guestSize {\n            cpus\n            memoryMib\n          }\n          volume {\n            __typename\n            ... on SandboxWorkVolumeDeclared {\n              name\n            }\n            ... on SandboxWorkVolumeInvalid {\n              detail\n            }\n          }\n          agentSocket {\n            __typename\n            ... on SandboxSocketPresent {\n              pathBasename\n            }\n            ... on SandboxSocketAbsent {\n              pathBasename\n            }\n            ... on SandboxSocketNonSocket {\n              fileKind\n            }\n            ... on SandboxSocketUnreadable {\n              unreadable\n            }\n          }\n          shimParity {\n            __typename\n            ... on SandboxShimMatched {\n              buildIdentity\n            }\n            ... on SandboxShimMismatch {\n              shimIdentity\n              serverIdentity\n            }\n            ... on SandboxShimUndeclared {\n              undeclared\n            }\n            ... on SandboxShimUnavailable {\n              detail\n            }\n          }\n          toolMetrics24h {\n            calls\n            deferred\n            failures\n            failureUnclassified\n            p50Ms\n            p95Ms\n            maxMs\n            failureClasses {\n              dependencyUnavailable\n              runtimeFailure\n              policyRejection\n              workflowRejection\n              operatorCancelled\n            }\n          }\n        }\n        ... on SandboxSshBoundKeeper {\n          keeper\n          backend\n          pool {\n            poolName\n            host\n            port\n            unixUser\n            remoteRoot\n            note\n            privateHome\n            maxSessions\n            activeSessions\n            reachability {\n              __typename\n              ... on SandboxSshProbePending {\n                pending\n              }\n              ... on SandboxSshReachable {\n                rttMs\n                measuredAtUnix\n              }\n              ... on SandboxSshUnreachable {\n                detail\n                measuredAtUnix\n              }\n            }\n            shimProbe {\n              __typename\n              ... on SandboxShimProbeAnswered {\n                protocolMajor\n                release\n                capabilities\n                observedAtUnix\n                bootChange\n              }\n              ... on SandboxShimProbeFailed {\n                atUnix\n                detail\n              }\n              ... on SandboxShimProbeNotAsked {\n                notAsked\n              }\n            }\n          }\n          session {\n            keeper\n            lastDispatch {\n              __typename\n              ... on SandboxPayloadFinished {\n                atUnix\n                processStatus\n                code\n              }\n              ... on SandboxDispatchFailed {\n                atUnix\n                failure\n                detail\n              }\n            }\n            toolMetrics24h {\n              calls\n              deferred\n              failures\n              failureUnclassified\n              p50Ms\n              p95Ms\n              maxMs\n              failureClasses {\n                dependencyUnavailable\n                runtimeFailure\n                policyRejection\n                workflowRejection\n                operatorCancelled\n              }\n            }\n          }\n        }\n        ... on SandboxSshUnboundKeeper {\n          keeper\n          backend\n          bindingState\n          remoteEndpoint\n          toolMetrics24h {\n            calls\n            deferred\n            failures\n            failureUnclassified\n            p50Ms\n            p95Ms\n            maxMs\n            failureClasses {\n              dependencyUnavailable\n              runtimeFailure\n              policyRejection\n              workflowRejection\n              operatorCancelled\n            }\n          }\n        }\n        ... on SandboxDockerKeeper {\n          keeper\n          backend\n          networkMode\n          toolMetrics24h {\n            calls\n            deferred\n            failures\n            failureUnclassified\n            p50Ms\n            p95Ms\n            maxMs\n            failureClasses {\n              dependencyUnavailable\n              runtimeFailure\n              policyRejection\n              workflowRejection\n              operatorCancelled\n            }\n          }\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "cbe825fe577eb6e50cdfdc270a45877e";

export default node;
