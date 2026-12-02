import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { TestBed } from '@angular/core/testing';
import { FriendsApiService } from './friends-api.service';

describe('FriendsApiService', () => {
  let api: FriendsApiService;
  let http: HttpTestingController;

  beforeEach(() => {
    TestBed.configureTestingModule({ providers: [provideHttpClient(), provideHttpClientTesting()] });
    api = TestBed.inject(FriendsApiService);
    http = TestBed.inject(HttpTestingController);
  });
  afterEach(() => http.verify());

  it('reads the three friend lists with credentials from the games relationships API', () => {
    for (const [call, path] of [[() => api.friends(), '/friends'], [() => api.incoming(), '/friends/incoming'], [() => api.outgoing(), '/friends/outgoing']] as const) {
      call().subscribe();
      const req = http.expectOne(`/games/api/relationships${path}`);
      expect(req.request.method).toBe('GET');
      expect(req.request.withCredentials).toBeTrue();
      req.flush([]);
    }
  });

  it('writes with the BFF body shape { other }', () => {
    api.request('alice').subscribe();
    let req = http.expectOne('/games/api/relationships/friends/request');
    expect(req.request.method).toBe('POST');
    expect(req.request.body).toEqual({ other: 'alice' });
    req.flush({});
    api.accept('bob').subscribe();
    req = http.expectOne('/games/api/relationships/friends/accept');
    expect(req.request.body).toEqual({ other: 'bob' });
    req.flush({});
    api.remove('carol').subscribe();
    req = http.expectOne('/games/api/relationships/friends/remove');
    expect(req.request.body).toEqual({ other: 'carol' });
    req.flush({});
  });

  it('searches and looks up through the member directory, naming no domain', () => {
    api.search('ali', 5).subscribe();
    let req = http.expectOne((r) => r.url === '/bff/user/directory/search');
    expect(req.request.params.get('q')).toBe('ali');
    expect(req.request.params.get('limit')).toBe('5');
    expect(req.request.params.has('domain')).toBeFalse();
    req.flush([]);
    api.lookup(['alice', 'bob']).subscribe();
    req = http.expectOne((r) => r.url === '/bff/user/directory/lookup');
    expect(req.request.params.getAll('names')).toEqual(['alice', 'bob']);
    expect(req.request.params.has('domain')).toBeFalse();
    req.flush([]);
  });
});
