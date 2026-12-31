import { initFederation } from '@angular-architects/native-federation';

// This bundle is used in two ways:
//   - the games portal loads the exposed component into its own page;
//   - on a mesh the gateway serves this page itself, at /games-rpg-maker/, and it starts here.
// Nothing in this file may import @angular/* directly: those names resolve only after
// initFederation() has written the import map.
initFederation()
  .then(() => import('./bootstrap'))
  .catch((err) => console.error(err));
