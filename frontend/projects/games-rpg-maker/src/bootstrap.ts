import { ChangeDetectionStrategy, Component, provideZoneChangeDetection } from '@angular/core';
import { provideHttpClient, withFetch } from '@angular/common/http';
import { bootstrapApplication } from '@angular/platform-browser';

import { RpgMakerRemoteComponent } from './app/rpg-maker-remote.component';

/**
 * The page around the maker when it is opened on its own. Requests are same-origin and
 * carry the sign-in cookie; the gateway turns it into a token for the maker's service.
 */
@Component({
  selector: 'app-maker-page',
  // Components repaint only when marked unless they say so; the maker inside is not marked.
  changeDetection: ChangeDetectionStrategy.Eager,
  standalone: true,
  imports: [RpgMakerRemoteComponent],
  template: `
    <nav class="maker-nav" aria-label="Games">
      <a href="/games/publish">&#8592; Publishing studio</a>
      <a href="/games">Games</a>
    </nav>
    <main><app-rpg-maker-remote></app-rpg-maker-remote></main>
  `,
  styles: [`
    .maker-nav { display: flex; gap: 1.5rem; padding: 0.75rem 1.5rem; border-bottom: 1px solid #2b2b45; }
    .maker-nav a { color: #b388ff; }
    .maker-nav a:focus-visible { outline: 2px solid #b388ff; outline-offset: 2px; }
  `],
})
class MakerPageComponent {}

// The maker keeps its state in plain fields, so it needs zone.js to repaint.
bootstrapApplication(MakerPageComponent, {
  providers: [provideZoneChangeDetection(), provideHttpClient(withFetch())],
}).catch((err) => console.error(err));
