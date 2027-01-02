/**
 * @generated SignedSource<<1f3adc537d4fe318d19002c4287d781b>>
 * @relayHash 0ef70c27cd379ea4979669c7f4f979d4
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 78f5c8a081dfb190004df30ba99bc39362866a43314ff6f84a8c14f16d085ab4

import { ConcreteRequest } from 'relay-runtime';
export type CausalWaterfallEdgeKind = "DELEGATE_COMPLETION" | "DELEGATION" | "PATCHBAY_DELIVERY" | "PATCHBAY_WAKE" | "VERIFICATION_FOLLOWUP" | "VERIFICATION_SUBMISSION" | "%future added value";
export type CausalWaterfallGap = "MISSING" | "UNREADABLE" | "%future added value";
export type CausalWaterfallNodeKind = "GAP" | "PATCHBAY_PASSAGE" | "TURN" | "VERIFICATION" | "%future added value";
export type KeeperCausalWaterfallRelayQuery$variables = {
  keeper: string;
  maxDepth?: number | null | undefined;
  maxNodes?: number | null | undefined;
  turnRef: string;
};
export type KeeperCausalWaterfallRelayQuery$data = {
  readonly causalWaterfall: {
    readonly edges: ReadonlyArray<{
      readonly childId: string;
      readonly kind: CausalWaterfallEdgeKind;
      readonly parentId: string;
    }>;
    readonly nodes: ReadonlyArray<{
      readonly cableId: string | null | undefined;
      readonly depth: number;
      readonly gap: CausalWaterfallGap | null | undefined;
      readonly id: string;
      readonly keeper: string;
      readonly kind: CausalWaterfallNodeKind;
      readonly patchId: string | null | undefined;
      readonly recordedAt: number | null | undefined;
      readonly requestLatencyMs: number | null | undefined;
      readonly turnRef: string | null | undefined;
      readonly verificationId: string | null | undefined;
    }>;
    readonly rootId: string;
    readonly scopeNotice: string;
    readonly truncated: boolean;
  };
};
export type KeeperCausalWaterfallRelayQuery = {
  response: KeeperCausalWaterfallRelayQuery$data;
  variables: KeeperCausalWaterfallRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeper"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "maxDepth"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "maxNodes"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "turnRef"
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v5 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      },
      {
        "kind": "Variable",
        "name": "maxDepth",
        "variableName": "maxDepth"
      },
      {
        "kind": "Variable",
        "name": "maxNodes",
        "variableName": "maxNodes"
      },
      {
        "kind": "Variable",
        "name": "turnRef",
        "variableName": "turnRef"
      }
    ],
    "concreteType": "CausalWaterfallResult",
    "kind": "LinkedField",
    "name": "causalWaterfall",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "rootId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "scopeNotice",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "truncated",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "CausalWaterfallNode",
        "kind": "LinkedField",
        "name": "nodes",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "id",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "depth",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeper",
            "storageKey": null
          },
          (v4/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "turnRef",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "recordedAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "requestLatencyMs",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "patchId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "cableId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "verificationId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "gap",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "CausalWaterfallEdge",
        "kind": "LinkedField",
        "name": "edges",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "parentId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "childId",
            "storageKey": null
          },
          (v4/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperCausalWaterfallRelayQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v3/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "KeeperCausalWaterfallRelayQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "0ef70c27cd379ea4979669c7f4f979d4",
    "id": "78f5c8a081dfb190004df30ba99bc39362866a43314ff6f84a8c14f16d085ab4",
    "metadata": {},
    "name": "KeeperCausalWaterfallRelayQuery",
    "operationKind": "query",
    "text": "query KeeperCausalWaterfallRelayQuery(\n  $keeper: String!\n  $turnRef: String!\n  $maxDepth: Int\n  $maxNodes: Int\n) {\n  causalWaterfall(keeper: $keeper, turnRef: $turnRef, maxDepth: $maxDepth, maxNodes: $maxNodes) {\n    rootId\n    scopeNotice\n    truncated\n    nodes {\n      id\n      depth\n      keeper\n      kind\n      turnRef\n      recordedAt\n      requestLatencyMs\n      patchId\n      cableId\n      verificationId\n      gap\n    }\n    edges {\n      parentId\n      childId\n      kind\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "1f4884d6ce8d868d4985fbe7c23a1540";

export default node;
