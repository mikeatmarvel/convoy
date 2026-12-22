# ChatGPT voice test

A plugin server with two made-up people, to find out whether ChatGPT voice can call a plugin
someone added themselves. It never reads Convoy's database. Delete it when the test is done:
`firebase functions:delete voicetest --project convoy-c1dbd`.

- Test: `npm install && npm test`
- Put it online (from `firebase/`): `firebase deploy --only functions:voice-test --project convoy-c1dbd`
