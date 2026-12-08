/**
 * @generated SignedSource<<2e277d2abadf3499293fa1090ac2bf10>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type RuntimeStorePartialReason = "DEPTH_LIMIT" | "ENTRY_LIMIT" | "SCAN_READ_FAILED" | "%future added value";
export type RuntimeStoreUnavailableReason = "NOT_A_DIRECTORY" | "ROOT_READ_FAILED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type HostStorageCardStoreRow_store$data = {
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
  readonly " $fragmentType": "HostStorageCardStoreRow_store";
};
export type HostStorageCardStoreRow_store$key = {
  readonly " $data"?: HostStorageCardStoreRow_store$data;
  readonly " $fragmentSpreads": FragmentRefs<"HostStorageCardStoreRow_store">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "HostStorageCardStoreRow_store",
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
  "type": "RuntimeStoreObservation",
  "abstractKey": null
};

(node as any).hash = "19a6dcf06a82a7da7d9a1c10763883fb";

export default node;
