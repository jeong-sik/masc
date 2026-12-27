/**
 * @generated SignedSource<<78c2954955dfdb3fdb7545931cbfb4c3>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardPost_post$data = {
  readonly attachments: ReadonlyArray<{
    readonly " $fragmentSpreads": FragmentRefs<"AttachmentNodes_attachments">;
  }>;
  readonly author: string;
  readonly authorRevision: string | null | undefined;
  readonly body: string;
  readonly closed: {
    readonly closedBy: string;
    readonly summary: string | null | undefined;
  } | null | undefined;
  readonly id: string;
  readonly media: ReadonlyArray<{
    readonly " $fragmentSpreads": FragmentRefs<"BoardTypedMedia_media">;
  }>;
  readonly postId: string;
  readonly title: string;
  readonly " $fragmentSpreads": FragmentRefs<"BoardAuthorKarma_entry" | "BoardComments_post" | "BoardPostChain_post" | "BoardPostHead_post" | "BoardPostModeration_post" | "BoardReactions_entry" | "BoardVotes_entry">;
  readonly " $fragmentType": "BoardPost_post";
};
export type BoardPost_post$key = {
  readonly " $data"?: BoardPost_post$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardPost_post">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "count"
    }
  ],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardPost_post",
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
      "name": "postId",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "author",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "authorRevision",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "title",
      "storageKey": null
    },
    {
      "kind": "InlineDataFragmentSpread",
      "name": "BoardAuthorKarma_entry",
      "selections": [
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "authorKarma",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "unreadableKarmaSources",
              "storageKey": null
            }
          ],
          "type": "BoardEntry",
          "abstractKey": "__isBoardEntry"
        }
      ],
      "args": null,
      "argumentDefinitions": []
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "body",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "BoardPostCloseState",
      "kind": "LinkedField",
      "name": "closed",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "closedBy",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "summary",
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
      "name": "attachments",
      "plural": true,
      "selections": [
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "AttachmentNodes_attachments"
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "media",
      "plural": true,
      "selections": [
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "BoardTypedMedia_media"
        }
      ],
      "storageKey": null
    },
    {
      "args": [
        {
          "kind": "Variable",
          "name": "count",
          "variableName": "count"
        }
      ],
      "kind": "FragmentSpread",
      "name": "BoardComments_post"
    },
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "BoardPostChain_post"
    },
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "BoardPostHead_post"
    },
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "BoardPostModeration_post"
    },
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "BoardReactions_entry"
    },
    {
      "args": null,
      "kind": "FragmentSpread",
      "name": "BoardVotes_entry"
    }
  ],
  "type": "BoardPost",
  "abstractKey": null
};

(node as any).hash = "58c465aef84d9dac900f0ff7fc975afc";

export default node;
