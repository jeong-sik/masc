/**
 * @generated SignedSource<<6acf2c74ba09394c9d4ceaf6a7128f24>>
 * @relayHash 1ee53d319c362b6fca93f2d0c25f6ec4
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f52387e386f5a6cd1103587f97f701ad37e778763d8c867db43e132e351fea42

import { ConcreteRequest } from 'relay-runtime';
export type WorldMemoryAct = "ADOPT" | "RESTART_READING" | "RESUME" | "SKIP_ITEM" | "SKIP_LINE" | "%future added value";
export type WorldMemoryEdgeKind = "CONTRADICTS" | "REFINES" | "SUPERSEDES" | "%future added value";
export type WorldMemoryReviewDecision = "CHECKED" | "LATER" | "UNREVIEWED" | "%future added value";
export type WorldMemorySnapshotKind = "ABSENT" | "NOT_A_SNAPSHOT_FILE" | "NOT_READ" | "PRESENT" | "%future added value";
export type WorldMemoryStage = "CANONICAL" | "CONSOLIDATED" | "MOLTED" | "SUPERSEDED" | "WORKING" | "%future added value";
export type WorldMemoryState = "AVAILABLE" | "MISSING" | "%future added value";
export type WorldMemoryWriterAlarm = "E1" | "E2" | "E3" | "E4" | "E5" | "W1" | "W2" | "W3" | "%future added value";
export type WorldMemoryWriterBacklog = "CAUGHT_UP" | "CHECK_FAILED" | "NO_OPEN_STORE" | "PAUSED" | "PENDING" | "%future added value";
export type WorldMemoryWriterLevel = "ERROR" | "OK" | "WARN" | "%future added value";
export type WorldMemoryWriterState = "ASKING" | "BOOTING" | "IDLE" | "REFUSED_AT_BOTTOM" | "RESTING" | "RETIRED" | "STOPPED" | "%future added value";
export type MemoryTabWorldMemoryQuery$variables = {
  includeWriters: boolean;
};
export type MemoryTabWorldMemoryQuery$data = {
  readonly worldMemory: {
    readonly claims: ReadonlyArray<{
      readonly category: string;
      readonly claim: string;
      readonly claimId: string;
      readonly facets: ReadonlyArray<string>;
      readonly revision: number;
      readonly scope: string;
      readonly stage: WorldMemoryStage;
      readonly supportCount: number;
      readonly supportingKeepers: ReadonlyArray<string>;
      readonly updatedSeq: number;
    }>;
    readonly digest: {
      readonly digestRevision: number;
      readonly factCount: number;
      readonly text: string;
    } | null | undefined;
    readonly edges: ReadonlyArray<{
      readonly createdSeq: number;
      readonly fromFactId: string;
      readonly kind: WorldMemoryEdgeKind;
      readonly reason: string;
      readonly toFactId: string;
    }>;
    readonly log: {
      readonly __typename: "WorldMemoryLogAvailable";
      readonly lastCommittedSeq: number;
    } | {
      readonly __typename: "WorldMemoryLogUnavailable";
      readonly error: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    } | null | undefined;
    readonly myReviews?: ReadonlyArray<{
      readonly changeId: string | null | undefined;
      readonly decision: WorldMemoryReviewDecision;
      readonly generation: number;
      readonly seq: number;
      readonly version: string;
    }> | null | undefined;
    readonly observerLimits: {
      readonly excerptChars: number;
      readonly questionChars: number;
    };
    readonly state: WorldMemoryState;
    readonly writers?: {
      readonly errorCount: number;
      readonly keepers: ReadonlyArray<{
        readonly alarms: ReadonlyArray<WorldMemoryWriterAlarm>;
        readonly availableActs: ReadonlyArray<WorldMemoryAct>;
        readonly backlog: WorldMemoryWriterBacklog;
        readonly hasLane: boolean | null | undefined;
        readonly keeper: string;
        readonly level: WorldMemoryWriterLevel;
        readonly snapshotFile: {
          readonly bytes: number | null | undefined;
          readonly kind: WorldMemorySnapshotKind;
          readonly sha: string | null | undefined;
        } | null | undefined;
        readonly state: WorldMemoryWriterState;
        readonly stopReason: string | null | undefined;
      }>;
      readonly warnCount: number;
    } | null | undefined;
  };
};
export type MemoryTabWorldMemoryQuery = {
  response: MemoryTabWorldMemoryQuery$data;
  variables: MemoryTabWorldMemoryQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "includeWriters"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "state",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WorldMemory",
    "kind": "LinkedField",
    "name": "worldMemory",
    "plural": false,
    "selections": [
      (v1/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldObserverLimits",
        "kind": "LinkedField",
        "name": "observerLimits",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "questionChars",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "excerptChars",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "condition": "includeWriters",
        "kind": "Condition",
        "passingValue": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "WorldMemoryReview",
            "kind": "LinkedField",
            "name": "myReviews",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "seq",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "version",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "decision",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "generation",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "changeId",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ]
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryDigest",
        "kind": "LinkedField",
        "name": "digest",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "text",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "factCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "digestRevision",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryClaim",
        "kind": "LinkedField",
        "name": "claims",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "claimId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "claim",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "stage",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "supportingKeepers",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "supportCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "category",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "scope",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "facets",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "revision",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "updatedSeq",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryEdge",
        "kind": "LinkedField",
        "name": "edges",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "fromFactId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "toFactId",
            "storageKey": null
          },
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "createdSeq",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "condition": "includeWriters",
        "kind": "Condition",
        "passingValue": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "WorldMemoryWriters",
            "kind": "LinkedField",
            "name": "writers",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "errorCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "warnCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "WorldMemoryWriter",
                "kind": "LinkedField",
                "name": "keepers",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "keeper",
                    "storageKey": null
                  },
                  (v1/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "level",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "alarms",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "backlog",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "hasLane",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "stopReason",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "availableActs",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "WorldMemorySnapshotFile",
                    "kind": "LinkedField",
                    "name": "snapshotFile",
                    "plural": false,
                    "selections": [
                      (v2/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "sha",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "bytes",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ]
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "log",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "__typename",
            "storageKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastCommittedSeq",
                "storageKey": null
              }
            ],
            "type": "WorldMemoryLogAvailable",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "error",
                "storageKey": null
              }
            ],
            "type": "WorldMemoryLogUnavailable",
            "abstractKey": null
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
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "MemoryTabWorldMemoryQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "MemoryTabWorldMemoryQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "1ee53d319c362b6fca93f2d0c25f6ec4",
    "id": "f52387e386f5a6cd1103587f97f701ad37e778763d8c867db43e132e351fea42",
    "metadata": {},
    "name": "MemoryTabWorldMemoryQuery",
    "operationKind": "query",
    "text": "query MemoryTabWorldMemoryQuery(\n  $includeWriters: Boolean!\n) {\n  worldMemory {\n    state\n    observerLimits {\n      questionChars\n      excerptChars\n    }\n    myReviews @skip(if: $includeWriters) {\n      seq\n      version\n      decision\n      generation\n      changeId\n    }\n    digest {\n      text\n      factCount\n      digestRevision\n    }\n    claims {\n      claimId\n      claim\n      stage\n      supportingKeepers\n      supportCount\n      category\n      scope\n      facets\n      revision\n      updatedSeq\n    }\n    edges {\n      fromFactId\n      toFactId\n      kind\n      reason\n      createdSeq\n    }\n    writers @include(if: $includeWriters) {\n      errorCount\n      warnCount\n      keepers {\n        keeper\n        state\n        level\n        alarms\n        backlog\n        hasLane\n        stopReason\n        availableActs\n        snapshotFile {\n          kind\n          sha\n          bytes\n        }\n      }\n    }\n    log {\n      __typename\n      ... on WorldMemoryLogAvailable {\n        lastCommittedSeq\n      }\n      ... on WorldMemoryLogUnavailable {\n        error\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "37c0edb618b3d0d217e36c5626875bcc";

export default node;
