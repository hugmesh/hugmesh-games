import { CommonModule } from '@angular/common';
import { Component, EventEmitter, Input, OnDestroy, Output, forwardRef, inject, signal } from '@angular/core';
import { ControlValueAccessor, NG_VALUE_ACCESSOR } from '@angular/forms';
import { FriendsApiService } from './friends-api.service';
import { MeshUser, ROLE_GROUPS, asRoleGroup, byRoleThenName } from './friends.model';

/** The shortest typed fragment that searches (the server enforces the same floor). */
export const MIN_QUERY = 2;
/** Quiet time after the last keystroke before a lookup is sent. */
export const DEBOUNCE_MS = 200;

/**
 * A type-to-find box for a mesh user: as someone types a name it offers people from the member directory (their
 * own domain; every domain for a superadmin), senior roles first with a role badge, and choosing one fills the box
 * with their username. Typing a full username by hand still works, so the list is a convenience and never a gate.
 *
 * It is a ControlValueAccessor, so a template uses it like a plain input with {@code [(ngModel)]}. ARIA combobox
 * pattern: the input owns focus; the list is a listbox whose active option is announced through
 * aria-activedescendant; Up/Down move, Enter picks, Escape closes. Enter with nothing highlighted is emitted as
 * {@link enterKey} so the parent's own "submit" (add a friend, grant access) still runs.
 */
@Component({
  selector: 'hug-games-user-picker',
  standalone: true,
  imports: [CommonModule],
  providers: [{ provide: NG_VALUE_ACCESSOR, useExisting: forwardRef(() => UserPickerComponent), multi: true }],
  styles: [`
    :host { position: relative; display: inline-block; min-width: 0; }
    input { width: 100%; min-width: 0; min-height: 2.5rem; box-sizing: border-box; font: inherit; padding: .45rem .6rem;
      background: var(--hug-bg-1, #fff); color: var(--hug-text, #111); border: 1px solid var(--hug-border, #888); border-radius: 6px; }
    .results { position: absolute; z-index: 20; left: 0; right: 0; margin: 2px 0 0; padding: 0; list-style: none;
      max-height: 14rem; overflow-y: auto; background: var(--hug-bg-1, #fff); color: var(--hug-fg, #111);
      border: 1px solid var(--hug-border, #888); border-radius: 6px; box-shadow: 0 4px 14px rgba(0,0,0,.25); }
    .results li { display: flex; gap: .5rem; align-items: baseline; padding: .4rem .6rem; cursor: pointer; }
    .results li.active, .results li:hover { background: var(--hug-accent-bg, #dde8ff); }
    .badge { font-size: .75em; padding: 0 .4rem; border-radius: 999px; border: 1px solid currentColor; opacity: .85; }
    .domain { margin-left: auto; opacity: .6; font-size: .8em; }
    .sr { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
  `],
  template: `
    <input type="text" [id]="inputId" [attr.data-testid]="testId" [placeholder]="placeholder"
           role="combobox" aria-autocomplete="list" autocomplete="off" autocapitalize="off" spellcheck="false"
           [attr.aria-expanded]="showList()" [attr.aria-controls]="listId"
           [attr.aria-activedescendant]="active() >= 0 ? optionId(active()) : null"
           [attr.aria-describedby]="describedBy || null" [disabled]="disabled()"
           [value]="value()" (input)="onInput($any($event.target).value)" (keydown)="onKey($event)" (blur)="onBlur()" />
    <ul *ngIf="showList()" class="results" role="listbox" [id]="listId" data-testid="picker-results">
      <li *ngFor="let u of results(); let i = index" role="option" [id]="optionId(i)" [class.active]="i === active()"
          [attr.aria-selected]="i === active()" [attr.data-testid]="'picker-option-' + u.username" (mousedown)="pick(u, $event)">
        <span class="name">{{ u.username }}</span>
        <span class="badge" *ngIf="roleLabel(u) as label" [attr.data-testid]="'picker-role-' + u.username">{{ label }}</span>
        <span class="domain" *ngIf="u.domain">{{ u.domain }}</span>
      </li>
    </ul>
    <span class="sr" role="status" aria-live="polite" data-testid="picker-status">{{ status() }}</span>
  `,
})
export class UserPickerComponent implements ControlValueAccessor, OnDestroy {
  private static nextId = 0;

  @Input() inputId = '';
  @Input() testId: string | null = null;
  @Input() placeholder = 'username';
  @Input() describedBy: string | null = '';
  /**
   * What choosing a person fills in. 'username' (default) for the friend boxes; 'subject' for the access-grant box,
   * whose rule keys on the Casdoor subject id. 'subject' lists only people the directory returned a subject for,
   * which it does only for callers who manage grants (anyone else sees no suggestions and types the id).
   */
  @Input() valueField: 'username' | 'subject' = 'username';
  /** Fired when Enter is pressed and no option is highlighted: the parent's own submit. */
  @Output() enterKey = new EventEmitter<void>();
  /** Fired with the chosen person when an option is picked. */
  @Output() picked = new EventEmitter<MeshUser>();

  private readonly api = inject(FriendsApiService);
  private readonly uid = UserPickerComponent.nextId++;

  readonly value = signal('');
  readonly results = signal<MeshUser[]>([]);
  readonly active = signal(-1);
  readonly open = signal(false);
  readonly status = signal('');
  readonly disabled = signal(false);

  private timer: ReturnType<typeof setTimeout> | null = null;
  private seq = 0;
  private onChange: (v: string) => void = () => {};
  private onTouched: () => void = () => {};

  get listId(): string { return `hug-games-user-picker-${this.uid}`; }
  optionId(i: number): string { return `${this.listId}-opt-${i}`; }
  showList(): boolean { return this.open() && this.results().length > 0; }

  /** The badge text: staff tiers are named, plain members get no badge. */
  roleLabel(u: MeshUser): string | null {
    const g = asRoleGroup(u.roleGroup);
    return g === 'member' ? null : (ROLE_GROUPS.find((x) => x.key === g)?.label.replace(/s$/, '') ?? null);
  }

  ngOnDestroy(): void { this.cancel(); }

  // ── ControlValueAccessor ──
  writeValue(v: string | null): void { this.value.set(v ?? ''); }
  registerOnChange(fn: (v: string) => void): void { this.onChange = fn; }
  registerOnTouched(fn: () => void): void { this.onTouched = fn; }
  setDisabledState(d: boolean): void { this.disabled.set(d); if (d) this.close(); }

  onInput(text: string): void {
    this.value.set(text);
    this.onChange(text);
    this.cancel();
    const frag = text.trim();
    if (frag.length < MIN_QUERY) { this.close(); this.status.set(''); return; }
    const mine = ++this.seq;
    this.timer = setTimeout(() => this.lookup(frag, mine), DEBOUNCE_MS);
  }

  onKey(ev: KeyboardEvent): void {
    const n = this.results().length;
    if (ev.key === 'ArrowDown' && this.showList()) { ev.preventDefault(); this.active.set((this.active() + 1) % n); }
    else if (ev.key === 'ArrowUp' && this.showList()) { ev.preventDefault(); this.active.set((this.active() - 1 + n) % n); }
    else if (ev.key === 'Escape' && this.open()) { ev.preventDefault(); this.close(); }
    else if (ev.key === 'Enter') {
      if (this.showList() && this.active() >= 0) { ev.preventDefault(); this.pick(this.results()[this.active()]); }
      else { this.enterKey.emit(); }
    }
  }

  onBlur(): void { this.onTouched(); this.close(); }

  pick(u: MeshUser, ev?: Event): void {
    ev?.preventDefault();   // keep focus in the box (a mousedown would blur it first)
    const chosen = this.valueField === 'subject' ? (u.subject ?? u.username) : u.username;
    this.value.set(chosen);
    this.onChange(chosen);
    this.close();
    this.status.set(`${u.username} selected`);
    this.picked.emit(u);
  }

  private lookup(frag: string, mine: number): void {
    this.api.search(frag).subscribe({
      next: (rows) => {
        if (mine !== this.seq) return;   // a newer keystroke owns the list
        const usable = [...(rows ?? [])]
          .filter((r) => !!r.username && (this.valueField !== 'subject' || !!r.subject))
          .sort(byRoleThenName);
        this.results.set(usable);
        this.active.set(-1);
        this.open.set(usable.length > 0);
        this.status.set(usable.length ? `${usable.length} people found` : 'No one found; type the full username');
      },
      error: () => {
        if (mine !== this.seq) return;
        this.close();
        this.status.set('Could not look people up; type the full username');
      },
    });
  }

  private cancel(): void { if (this.timer) { clearTimeout(this.timer); this.timer = null; } }
  private close(): void { this.open.set(false); this.active.set(-1); }
}
