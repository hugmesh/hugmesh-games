import { MeshUser, Person, bareName, byRoleThenName, groupPeople, toPerson } from './friends.model';

const user = (username: string, roleGroup: MeshUser['roleGroup']): MeshUser => ({ username, matrixLocalpart: username, domain: 'brandx', roleGroup });

describe('friends model', () => {
  it('strips a realm label to the bare username every write call takes', () => {
    expect(bareName('alice')).toBe('alice');
    expect(bareName('alice (brand-y)')).toBe('alice');
    expect(bareName('  bob  (other realm) ')).toBe('bob');
  });

  it('labels a person from the directory and shows anyone it does not know as a member', () => {
    const dir = new Map([['ann', user('ann', 'admin')]]);
    expect(toPerson('ann', dir)).toEqual({ name: 'ann', display: 'ann', group: 'admin' });
    expect(toPerson('zed (brand-y)', dir)).toEqual({ name: 'zed', display: 'zed (brand-y)', group: 'member' });
    expect(toPerson('odd', new Map([['odd', { ...user('odd', 'member'), roleGroup: 'root' as never }]])).group).toBe('member');
  });

  it('divides people under role headings, most senior first, A to Z, leaving out empty headings', () => {
    const people: Person[] = [
      { name: 'zoe', display: 'zoe', group: 'member' },
      { name: 'max', display: 'max', group: 'moderator' },
      { name: 'ann', display: 'ann', group: 'admin' },
      { name: 'Bea', display: 'Bea', group: 'member' },
      { name: 'root', display: 'root', group: 'superadmin' },
    ];
    const groups = groupPeople(people);
    expect(groups.map((g) => g.key)).toEqual(['superadmin', 'admin', 'moderator', 'member']);
    expect(groups.find((g) => g.key === 'member')!.people.map((p) => p.name)).toEqual(['Bea', 'zoe']);
    expect(groupPeople([{ name: 'a', display: 'a', group: 'member' }]).map((g) => g.key)).toEqual(['member']);
    expect(groupPeople([])).toEqual([]);
  });

  it('orders search results senior roles first, then A to Z', () => {
    const rows = [user('zoe', 'member'), user('ann', 'member'), user('max', 'moderator'), user('root', 'superadmin')];
    expect(rows.sort(byRoleThenName).map((u) => u.username)).toEqual(['root', 'max', 'ann', 'zoe']);
  });
});
