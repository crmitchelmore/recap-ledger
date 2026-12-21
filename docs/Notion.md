# Connect Notion on Mac

In **Destinations**, choose **Connect Notion**. Browser sign-in requires an active OAuth registration. If the service reports that setup is pending, expand **Use an integration token**. Both methods use the same page picker.

1. Authorise your workspace and share only a dedicated private parent page. For a token, share the page with its connection using Notion's **Add connections** menu, then paste the token into the secure field.
2. Search by title and choose the parent page. The last eight characters of its ID help distinguish similar titles. If indexing is delayed, wait and select **Refresh**.
3. **Test Connection** checks read access to the page and its children. It does not write to Notion or prove write permissions. The integration needs read, insert and update content permissions.
4. Enable **Sync monthly pages** and save changes. If you want to preview first, leave scheduling off. **Preview Changes** reads the destination. **Verify & Sync** publishes the entire local archive. Avoid editing generated pages.
5. Turn off sync to pause it. **Disconnect** removes the saved grant, disables sync and leaves previously published pages in place. For OAuth it also requests revocation. If revocation fails, retry or forget locally and remove the connection in Notion. Revoke manually supplied tokens in Notion. Reconnecting replaces the saved grant. Re-select your destination before re-enabling sync.

The Mac app saves its credential in the login Keychain. The saved settings include a random connection identifier and the selected page ID. A missing grant fails closed. The CLI still uses its own Keychain entry or environment token. Existing managed workers use their own connector, so their settings stay separate.

## Data flow

Connecting is optional. During browser sign-in a Vercel function processes the Notion authorisation code, token exchange, refresh and revocation. It has no database or application logging. Infrastructure providers may retain request metadata, including callback URLs. The callback is browser-bound, and the short-lived handoff requires a verifier held by the app. The app sends page searches, permission checks and recap content directly to Notion. Manual token connections skip the hosted service. Workspace and page names can be private.

## Maintainer setup

Create an [OAuth integration](https://app.notion.com/developers/connections) suitable for the intended installation scope. Follow [Notion's authorisation guide](https://developers.notion.com/guides/get-started/authorization). For the official build, register exactly:

```
https://recap-ledger-auth.vercel.app/api/callback
```

Deploy only the `oauth/` directory as a Node Vercel project. Configure production-only `NOTION_CLIENT_ID` and sensitive `NOTION_CLIENT_SECRET` environment variables and redeploy. Never put the client secret in the app, source, console output or screenshots. For a fork, change both `AUTH_ORIGIN` on the server and `NotionAPI.broker` in the Mac source to your own HTTPS origin. The server rejects unexpected hosts. Use a unique reverse-DNS scheme for a separate distribution.

Run `node --test oauth/flow.test.mjs`, `swift test --package-path macOS` and `python3 -B -W error -m unittest`. The status route reports configuration presence only. Before advertising browser sign-in, authorise a test workspace, select a private page, test access, preview and verify a synthetic archive, revoke and reconnect. Do not use real recaps as public fixtures.
