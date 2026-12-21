/**
 * @generated SignedSource<<29e23f72487082c68840705924326503>>
 * @relayHash a7104a881ce0706e7a0569f822bc4317
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 0c0d7789f90ac844710e49e734605faff02a414bd2e510861c466b7ac8bb165f

import { ConcreteRequest } from 'relay-runtime';
export type WorldMemoryAct = "ADOPT" | "RESTART_READING" | "RESUME" | "SKIP_ITEM" | "SKIP_LINE" | "%future added value";
export type WorldMemoryEdgeKind = "CONTRADICTS" | "REFINES" | "SUPERSEDES" | "%future added value";
export type WorldMemorySnapshotKind = "ABSENT" | "NOT_A_SNAPSHOT_FILE" | "NOT_READ" | "PRESENT" | "%future added value";
export type WorldMemoryStage = "CANONICAL" | "CONSOLIDATED" | "MOLTED" | "SUPERSEDED" | "WORKING" | "%future added value";
export type WorldMemoryState = "AVAILABLE" | "MISSING" | "%future added value";
export type WorldMemoryWriterState = "ASKING" | "BOOTING" | "IDLE" | "REFUSED_AT_BOTTOM" | "RESTING" | "RETIRED" | "STOPPED" | "%future added value";
export type MemoryTabWorldMemoryQuery$variables = Record<PropertyKey, never>;
export type MemoryTabWorldMemoryQuery$data = {
  readonly worldMemory: {
    readonly claims: ReadonlyArray<{
      readonly category: string;
      readonly claim: string;
      readonly claimId: string;
      readonly facets: ReadonlyArray<string>;
      readonly proposals: ReadonlyArray<{
        readonly keeperId: string;
        readonly sourceFactIds: ReadonlyArray<string>;
      }>;
      readonly revision: number;
      readonly scope: string;
      readonly stage: WorldMemoryStage;
      readonly supportCount: number;
      readonly supportingKeepers: ReadonlyArray<string>;
    }>;
    readonly conflicts: ReadonlyArray<{
      readonly fromFactId: string;
      readonly members: ReadonlyArray<{
        readonly category: string;
        readonly claim: string;
        readonly claimId: string;
        readonly stage: WorldMemoryStage;
        readonly supportingKeepers: ReadonlyArray<string>;
      }>;
      readonly reason: string;
      readonly toFactId: string;
    }>;
    readonly digest: {
      readonly artifactCount: number;
      readonly canonicalCount: number;
      readonly digestRevision: number;
      readonly factCount: number;
      readonly resourceCount: number;
      readonly sha256: string;
      readonly text: string;
      readonly wikiCount: number;
    } | null | undefined;
    readonly edges: ReadonlyArray<{
      readonly createdSeq: number;
      readonly fromFactId: string;
      readonly kind: WorldMemoryEdgeKind;
      readonly reason: string;
      readonly toFactId: string;
    }>;
    readonly indexCount: number;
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
    readonly state: WorldMemoryState;
    readonly writers: {
      readonly errorCount: number;
      readonly keepers: ReadonlyArray<{
        readonly availableActs: ReadonlyArray<WorldMemoryAct>;
        readonly keeper: string;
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
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "state",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "claimId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "claim",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "stage",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "supportingKeepers",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "category",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "fromFactId",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "toFactId",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v10 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WorldMemory",
    "kind": "LinkedField",
    "name": "worldMemory",
    "plural": false,
    "selections": [
      (v0/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "indexCount",
        "storageKey": null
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
            "name": "sha256",
            "storageKey": null
          },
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
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "canonicalCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "wikiCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "artifactCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "resourceCount",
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
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "supportCount",
            "storageKey": null
          },
          (v5/*:: as any*/),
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
            "concreteType": "WorldMemoryProposal",
            "kind": "LinkedField",
            "name": "proposals",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "keeperId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "sourceFactIds",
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
        "concreteType": "WorldMemoryEdge",
        "kind": "LinkedField",
        "name": "edges",
        "plural": true,
        "selections": [
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          (v9/*:: as any*/),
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
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryConflict",
        "kind": "LinkedField",
        "name": "conflicts",
        "plural": true,
        "selections": [
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          (v9/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "WorldMemoryClaim",
            "kind": "LinkedField",
            "name": "members",
            "plural": true,
            "selections": [
              (v1/*:: as any*/),
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v5/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      },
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
              (v0/*:: as any*/),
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
                  (v8/*:: as any*/),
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "MemoryTabWorldMemoryQuery",
    "selections": (v10/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "MemoryTabWorldMemoryQuery",
    "selections": (v10/*:: as any*/)
  },
  "params": {
    "cacheID": "a7104a881ce0706e7a0569f822bc4317",
    "id": "0c0d7789f90ac844710e49e734605faff02a414bd2e510861c466b7ac8bb165f",
    "metadata": {},
    "name": "MemoryTabWorldMemoryQuery",
    "operationKind": "query",
    "text": "query MemoryTabWorldMemoryQuery {\n  worldMemory {\n    state\n    indexCount\n    digest {\n      sha256\n      text\n      factCount\n      digestRevision\n      canonicalCount\n      wikiCount\n      artifactCount\n      resourceCount\n    }\n    claims {\n      claimId\n      claim\n      stage\n      supportingKeepers\n      supportCount\n      category\n      scope\n      facets\n      revision\n      proposals {\n        keeperId\n        sourceFactIds\n      }\n    }\n    edges {\n      fromFactId\n      toFactId\n      kind\n      reason\n      createdSeq\n    }\n    conflicts {\n      fromFactId\n      toFactId\n      reason\n      members {\n        claimId\n        claim\n        stage\n        supportingKeepers\n        category\n      }\n    }\n    writers {\n      errorCount\n      warnCount\n      keepers {\n        keeper\n        state\n        stopReason\n        availableActs\n        snapshotFile {\n          kind\n          sha\n          bytes\n        }\n      }\n    }\n    log {\n      __typename\n      ... on WorldMemoryLogAvailable {\n        lastCommittedSeq\n      }\n      ... on WorldMemoryLogUnavailable {\n        error\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9727293a49a9f03eba825dc83476cdb5";

export default node;
