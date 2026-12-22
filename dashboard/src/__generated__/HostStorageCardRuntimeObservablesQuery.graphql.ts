/**
 * @generated SignedSource<<770c13db7500fd8f4fa42e14a26ff679>>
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
    "cacheID": "68ed228f38569d920d0a958ae4636d4d",
    "id": "7e75b3744b1ff50ea1e99fd5198ec96cedf7bab7f0824999c29d76059999ca12",
    "metadata": {},
    "name": "HostStorageCardRuntimeObservablesQuery",
    "operationKind": "query",
    "text": "query HostStorageCardRuntimeObservablesQuery {\n  runtimeObservables {\n    ...HostStorageCardStores_observables\n  }\n}\n\nfragment HostStorageCardStoreRow_store on RuntimeStoreObservation {\n  store\n  observedAt\n  read {\n    __typename\n    ... on RuntimeStoreComplete {\n      bytes\n      files\n    }\n    ... on RuntimeStorePartial {\n      observedBytes\n      observedFiles\n      reasons\n    }\n    ... on RuntimeStoreMissing {\n      missing\n    }\n    ... on RuntimeStoreUnavailable {\n      reason\n    }\n  }\n}\n\nfragment HostStorageCardStores_observables on RuntimeObservablesSnapshot {\n  stores {\n    store\n    read {\n      __typename\n      ... on RuntimeStoreComplete {\n        bytes\n      }\n      ... on RuntimeStorePartial {\n        observedBytes\n      }\n      ... on RuntimeStoreMissing {\n        __typename\n      }\n      ... on RuntimeStoreUnavailable {\n        __typename\n      }\n    }\n    ...HostStorageCardStoreRow_store\n  }\n}\n"
  }
};

(node as any).hash = "a015d86ebb31b1473d622ffad9c5baee";

export default node;
