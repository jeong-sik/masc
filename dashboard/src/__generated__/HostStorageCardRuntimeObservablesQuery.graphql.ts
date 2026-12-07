/**
 * @generated SignedSource<<bd4ed12c1e5a6e3e60847dd894d8a094>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type RuntimeStorePartialReason = "DEPTH_LIMIT" | "ENTRY_LIMIT" | "SCAN_READ_FAILED" | "%future added value";
export type RuntimeStoreUnavailableReason = "NOT_A_DIRECTORY" | "ROOT_READ_FAILED" | "%future added value";
export type HostStorageCardRuntimeObservablesQuery$variables = Record<PropertyKey, never>;
export type HostStorageCardRuntimeObservablesQuery$data = {
  readonly runtimeObservables: {
    readonly stores: ReadonlyArray<{
      readonly observedAt: number;
      readonly read: {
        readonly __typename: "RuntimeStoreComplete";
        readonly bytes: string;
        readonly files: number;
      } | {
        readonly __typename: "RuntimeStoreMissing";
        readonly missing: boolean;
      } | {
        readonly __typename: "RuntimeStorePartial";
        readonly observedBytes: string;
        readonly observedFiles: number;
        readonly reasons: ReadonlyArray<RuntimeStorePartialReason>;
      } | {
        readonly __typename: "RuntimeStoreUnavailable";
        readonly reason: RuntimeStoreUnavailableReason;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly store: string;
    }>;
  };
};
export type HostStorageCardRuntimeObservablesQuery = {
  response: HostStorageCardRuntimeObservablesQuery$data;
  variables: HostStorageCardRuntimeObservablesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "RuntimeObservablesSnapshot",
    "kind": "LinkedField",
    "name": "runtimeObservables",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeStoreObservation",
        "kind": "LinkedField",
        "name": "stores",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "store",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "observedAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "read",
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
                    "name": "bytes",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "files",
                    "storageKey": null
                  }
                ],
                "type": "RuntimeStoreComplete",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "observedBytes",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "observedFiles",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "reasons",
                    "storageKey": null
                  }
                ],
                "type": "RuntimeStorePartial",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "missing",
                    "storageKey": null
                  }
                ],
                "type": "RuntimeStoreMissing",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "reason",
                    "storageKey": null
                  }
                ],
                "type": "RuntimeStoreUnavailable",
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
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "HostStorageCardRuntimeObservablesQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "HostStorageCardRuntimeObservablesQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "2bbe5a6ca72d58b22278215d0402ba41",
    "id": null,
    "metadata": {},
    "name": "HostStorageCardRuntimeObservablesQuery",
    "operationKind": "query",
    "text": "query HostStorageCardRuntimeObservablesQuery {\n  runtimeObservables {\n    stores {\n      store\n      observedAt\n      read {\n        __typename\n        ... on RuntimeStoreComplete {\n          bytes\n          files\n        }\n        ... on RuntimeStorePartial {\n          observedBytes\n          observedFiles\n          reasons\n        }\n        ... on RuntimeStoreMissing {\n          missing\n        }\n        ... on RuntimeStoreUnavailable {\n          reason\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "88783bcf972527d0816087a4ec38d5ad";

export default node;
