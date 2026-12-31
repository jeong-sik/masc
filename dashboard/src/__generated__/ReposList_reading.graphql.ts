/**
 * @generated SignedSource<<bbeeba4c530a2dccb968b081a5a7d492>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ReposList_reading$data = {
  readonly repositoriesError: string | null | undefined;
  readonly " $fragmentType": "ReposList_reading";
};
export type ReposList_reading$key = {
  readonly " $data"?: ReposList_reading$data;
  readonly " $fragmentSpreads": FragmentRefs<"ReposList_reading">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "ReposList_reading",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "repositoriesError",
      "storageKey": null
    }
  ],
  "type": "RepositoryPulls",
  "abstractKey": null
};

(node as any).hash = "4c5d39708bece6caa60aadb8c3e0208c";

export default node;
