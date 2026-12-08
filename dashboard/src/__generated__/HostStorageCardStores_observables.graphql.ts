/**
 * @generated SignedSource<<acbceeb5f6b69a4042303d594eaccd9b>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type HostStorageCardStores_observables$data = {
  readonly stores: ReadonlyArray<{
    readonly read: {
      readonly __typename: "RuntimeStoreComplete";
      readonly bytes: string;
    } | {
      readonly __typename: "RuntimeStoreMissing";
      readonly __typename: "RuntimeStoreMissing";
    } | {
      readonly __typename: "RuntimeStorePartial";
      readonly observedBytes: string;
    } | {
      readonly __typename: "RuntimeStoreUnavailable";
      readonly __typename: "RuntimeStoreUnavailable";
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly store: string;
    readonly " $fragmentSpreads": FragmentRefs<"HostStorageCardStoreRow_store">;
  }>;
  readonly " $fragmentType": "HostStorageCardStores_observables";
};
export type HostStorageCardStores_observables$key = {
  readonly " $data"?: HostStorageCardStores_observables$data;
  readonly " $fragmentSpreads": FragmentRefs<"HostStorageCardStores_observables">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "HostStorageCardStores_observables",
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
                }
              ],
              "type": "RuntimeStorePartial",
              "abstractKey": null
            }
          ],
          "storageKey": null
        },
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "HostStorageCardStoreRow_store"
        }
      ],
      "storageKey": null
    }
  ],
  "type": "RuntimeObservablesSnapshot",
  "abstractKey": null
};

(node as any).hash = "52970b030a4dcd71d835bdda611e7f89";

export default node;
