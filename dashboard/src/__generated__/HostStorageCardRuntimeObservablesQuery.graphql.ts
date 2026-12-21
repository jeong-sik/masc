/**
 * @generated SignedSource<<bed803ecb057ffd0288cd2adf6abe2a5>>
 * @relayHash 68ed228f38569d920d0a958ae4636d4d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7e75b3744b1ff50ea1e99fd5198ec96cedf7bab7f0824999c29d76059999ca12

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type HostStorageCardRuntimeObservablesQuery$variables = Record<PropertyKey, never>;
export type HostStorageCardRuntimeObservablesQuery$data = {
  readonly runtimeObservables: {
    readonly " $fragmentSpreads": FragmentRefs<"HostStorageCardStores_observables">;
  };
};
export type HostStorageCardRuntimeObservablesQuery = {
  response: HostStorageCardRuntimeObservablesQuery$data;
  variables: HostStorageCardRuntimeObservablesQuery$variables;
};

const node: ConcreteRequest = {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "HostStorageCardRuntimeObservablesQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeObservablesSnapshot",
        "kind": "LinkedField",
        "name": "runtimeObservables",
        "plural": false,
        "selections": [
          {
            "args": null,
            "kind": "FragmentSpread",
            "name": "HostStorageCardStores_observables"
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "HostStorageCardRuntimeObservablesQuery",
    "selections": [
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
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "observedAt",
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
  "params": {
    "id": "7e75b3744b1ff50ea1e99fd5198ec96cedf7bab7f0824999c29d76059999ca12",
    "metadata": {},
    "name": "HostStorageCardRuntimeObservablesQuery",
    "operationKind": "query",
    "text": null
  }
};

(node as any).hash = "a015d86ebb31b1473d622ffad9c5baee";

export default node;
