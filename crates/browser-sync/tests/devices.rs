//! Several browsers with files of their own, one account, and the real server.

use browser_core::{
    disk::Disk,
    history::Page,
    store::{Bookmark, Store},
};
use browser_sync::{Changes, DAYS, Engine, Error, Parts, forget};
use std::{
    io::{Read, Write},
    net::{SocketAddr, TcpStream},
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicI64, Ordering::Relaxed},
    },
    time::Instant,
};
use sync_core::{
    api::Problem,
    client::{Client, Outcome},
    keys::RecoveryCode,
    random,
    request::{DeviceKey, Signed},
};
use sync_server::{App, Config, SignUp, mail::Mail, new_secret, serve};

const MAUI: &str = "maui@example.org";
const PASSWORD: &str = "slow the sun down";
const ALL: Parts = Parts { bookmarks: true, history: true };
const DAY: i64 = 86_400;

/// What happens to a request: nothing, or it does not get there, or its answer gets lost.
type Weather = Arc<Mutex<Box<dyn FnMut(&str) -> [bool; 2] + Send>>>;

struct Server {
    address: SocketAddr,
    folder: PathBuf,
    mails: Arc<Mutex<Vec<(String, String)>>>,
    now: Clock,
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.folder);
    }
}

struct Device {
    disk: Arc<Disk>,
    engine: Engine,
    weather: Weather,
    now: Clock,
}

/// All have the same time.
#[derive(Clone)]
struct Clock(Arc<AtomicI64>);

impl Clock {
    fn get(&self) -> i64 {
        self.0.load(Relaxed)
    }

    fn add(&self, seconds: i64) -> i64 {
        self.0.fetch_add(seconds, Relaxed) + seconds
    }
}

impl Server {
    fn start() -> Self {
        let folder = std::env::temp_dir().join(format!("browser-sync-{:032x}", u128::from_be_bytes(random())));
        std::fs::create_dir_all(&folder).unwrap();
        let mails = Arc::<Mutex<Vec<_>>>::default();
        let config = Config {
            sign_up: SignUp::Open,
            mail: Mail::Keep(mails.clone()),
            domain: None,
            address_header: None,
            max_bytes: 100 << 20,
            max_records: 200_000,
            max_feedback: 0,
        };
        let app = Arc::new(App::new(&new_secret(), &folder.join("sync.db"), config).unwrap());
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let address = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().unwrap();
            runtime.block_on(async { serve(app, tokio::net::TcpListener::from_std(listener).unwrap()).await })
        });
        Self { address, folder, mails, now: Clock(Arc::new(AtomicI64::new(1_800_000_000))) }
    }

    fn device(&self, email: &str, profile: &str) -> Device {
        let store = Store::in_memory().unwrap();
        store.add_profile(profile, &format!("{:032x}", u128::from_be_bytes(random())), "", "").unwrap();
        let disk = Arc::new(Disk::new(store));
        let (engine, weather) = self.engine(email, &disk);
        Device { engine, disk, weather, now: self.now.clone() }
    }

    /// The first one with this address signs up.
    fn engine(&self, email: &str, disk: &Arc<Disk>) -> (Engine, Weather) {
        let (address, weather) = (self.address, Weather::new(Mutex::new(Box::new(|_| [false; 2]))));
        let sky = weather.clone();
        let post = move |path: &str, body: &[u8], signed: Option<&Signed>| {
            let [is_lost, is_answer_lost] = sky.lock().unwrap()(path);
            let answer = if is_lost { None } else { Some(post(address, path, body, signed)) };
            answer.filter(|_| !is_answer_lost).ok_or(sync_core::Error::Offline)
        };
        let mut client = Client::new(DeviceKey::new(), Box::new(post));
        // Every password takes 256 MB.
        static TURN: Mutex<()> = Mutex::new(());
        let _turn = TURN.lock().unwrap_or_else(|e| e.into_inner());
        let mails = || self.mails.lock().unwrap().iter().filter(|(to, _)| to == email).count();
        let keys = if mails() == 0 {
            let ticket = client.send_code(email, "").unwrap();
            let text = self.mails.lock().unwrap().last().unwrap().1.clone();
            let code: String = text.lines().next().unwrap().chars().filter(char::is_ascii_digit).collect();
            client.sign_up(ticket, &code, PASSWORD, &RecoveryCode::new(), "Mac").unwrap()
        } else {
            let Ok(Outcome::Done(keys)) = client.sign_in(email, PASSWORD) else { panic!("cannot sign in") };
            keys
        };
        (Engine::new(disk.clone(), client, keys), weather)
    }
}

fn post(address: SocketAddr, path: &str, body: &[u8], signed: Option<&Signed>) -> (u16, Vec<u8>) {
    let mut stream = TcpStream::connect(address).unwrap();
    let mut head = format!("POST {path} HTTP/1.1\r\nHost: sync\r\nConnection: close\r\n");
    head += &format!("Content-Length: {}\r\n", body.len());
    if let Some(Signed { digest, input, signature }) = signed {
        head += &format!("Content-Digest: {digest}\r\nSignature-Input: {input}\r\nSignature: {signature}\r\n");
    }
    stream.write_all(&[head.as_bytes(), b"\r\n", body].concat()).unwrap();
    let mut answer = vec![];
    stream.read_to_end(&mut answer).unwrap();
    let end = answer.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    let status = String::from_utf8_lossy(&answer[..end]).split(' ').nth(1).unwrap().parse().unwrap();
    (status, answer[end + 4..].to_vec())
}

fn mark(url: &str, title: &str, added: i64, folder: &str) -> Bookmark {
    Bookmark { url: url.into(), title: title.into(), added, folder: folder.into() }
}

type ById = (Vec<(i64, Bookmark)>, Vec<(i64, Page)>);
type Everything = Vec<(String, String, Vec<Bookmark>, Vec<Page>)>;

impl Device {
    fn on_disk<T: Send + 'static>(&self, job: impl FnOnce(&mut Store) -> T + Send + 'static) -> T {
        self.disk.ask(job).unwrap()
    }

    fn save(&self, profile: i64, mark: Bookmark) {
        self.on_disk(move |s| s.save_bookmark(profile, &mark).unwrap());
    }

    fn visit(&self, profile: i64, url: &str, title: &str, now: i64) {
        let (url, title) = (url.to_owned(), title.to_owned());
        self.on_disk(move |s| s.visit(profile, &url, &title, now).unwrap());
    }

    fn try_sync(&mut self, parts: Parts) -> (Changes, Result<(), Error>) {
        let mut changes = Changes::default();
        let result = self.engine.run(parts, self.now.add(60), &mut changes);
        (changes, result)
    }

    fn sync(&mut self) -> Changes {
        let (mut marks, mut pages) = self.by_id();
        let (changes, result) = self.try_sync(ALL);
        result.unwrap();
        // What is in memory follows with the changes alone.
        for (id, before, after) in &changes.bookmarks {
            let place = marks.iter().position(|m| before.as_ref().is_some_and(|b| m == &(*id, b.clone())));
            assert_eq!(place.is_some(), before.is_some());
            place.map(|i| marks.remove(i));
            marks.extend(after.clone().map(|m| (*id, m)));
        }
        for (id, url, after) in &changes.pages {
            pages.retain(|(profile, p)| (profile, &p.url) != (id, url));
            pages.extend(after.clone().map(|p| (*id, p)));
        }
        marks.sort_by_key(|(id, m)| (*id, m.url.clone(), m.folder.clone()));
        pages.sort_by_key(|(id, p)| (*id, p.url.clone()));
        assert_eq!((marks, pages), self.by_id());
        changes
    }

    fn by_id(&self) -> ById {
        self.on_disk(|s| {
            let (mut marks, mut pages) = (vec![], vec![]);
            for id in s.profiles().unwrap().iter().map(|p| p.id) {
                marks.extend(s.bookmarks(id).unwrap().into_iter().map(|m| (id, m)));
                pages.extend(s.pages(id).unwrap().into_iter().map(|p| (id, p)));
            }
            marks.sort_by_key(|(id, m)| (*id, m.url.clone(), m.folder.clone()));
            pages.sort_by_key(|(id, p)| (*id, p.url.clone()));
            (marks, pages)
        })
    }

    /// By profile, whatever its id is here.
    fn all(&self) -> Everything {
        self.on_disk(|s| {
            let mut all: Everything = vec![];
            for p in s.profiles().unwrap() {
                let (marks, mut pages) = (s.bookmarks(p.id).unwrap(), s.pages(p.id).unwrap());
                pages.sort_by(|a, b| a.url.cmp(&b.url));
                all.push((p.name, p.color, marks, pages));
            }
            all.sort_by(|a, b| a.0.cmp(&b.0));
            all
        })
    }

    fn urls(&self, profile: i64) -> Vec<String> {
        self.on_disk(move |s| {
            let mut urls: Vec<_> = s.pages(profile).unwrap().into_iter().map(|p| p.url).collect();
            urls.sort();
            urls
        })
    }

    /// Of the account, as this one knows it.
    fn records(&self) -> usize {
        self.on_disk(|s| s.sync_rows().unwrap().iter().filter(|r| r.record.contains("\"k\"")).count())
    }

    fn visits(&self, url: &'static str) -> u32 {
        self.on_disk(move |s| s.page(1, url).unwrap().unwrap().visits)
    }
}

#[test]
fn two_browsers_become_the_same_and_stay_it() {
    let server = Server::start();
    let mut mac = server.device(MAUI, "Personal");
    let t = mac.now.get();
    mac.save(1, mark("https://kea.nz/", "Kea", t - 500, "Birds"));
    mac.save(1, mark("https://kea.nz/", "Kea again", t - 400, ""));
    for i in 0..3 {
        mac.visit(1, "https://kea.nz/", "Kea", t - 90 + i);
    }
    assert_eq!(mac.sync(), Changes::default(), "nothing is new for the first one");
    assert_eq!(mac.sync(), Changes::default());

    let mut laptop = server.device(MAUI, "Personal");
    laptop.save(1, mark("https://kea.nz/", "My kea", t - 9000, "Birds"));
    laptop.save(1, mark("https://weka.nz/", "Weka", t - 300, "Birds\nBig"));
    laptop.visit(1, "https://kea.nz/", "", t - 20);
    laptop.visit(1, "https://weka.nz/", "Weka", t - 10);
    let new = laptop.sync();
    assert!(!new.profiles && new.bookmarks.len() == 2 && new.pages.len() == 1, "{new:?}");
    let new = mac.sync();
    assert_eq!(new.bookmarks, [(1, None, Some(mark("https://weka.nz/", "Weka", t - 300, "Birds\nBig")))]);
    assert_eq!(mac.all(), laptop.all());
    assert_eq!((mac.visits("https://kea.nz/"), mac.all()[0].2.len()), (3, 3));

    // Both at once, on the same page and the same bookmark.
    mac.visit(1, "https://kea.nz/", "Kea!", mac.now.get() + 1);
    laptop.visit(1, "https://kea.nz/", "", laptop.now.get() + 5);
    laptop.visit(1, "https://kea.nz/", "", laptop.now.get() + 6);
    mac.save(1, mark("https://weka.nz/", "Weka 1", 0, "Birds\nBig"));
    mac.sync();
    laptop.save(1, mark("https://weka.nz/", "Weka 2", 0, "Birds\nBig"));
    laptop.sync();
    mac.sync();
    laptop.sync();
    assert_eq!(mac.all(), laptop.all());
    assert_eq!(mac.visits("https://kea.nz/"), 6);
    let same = mac.on_disk(|s| (s.page(1, "https://kea.nz/").unwrap().unwrap().title, s.bookmarks(1).unwrap()));
    assert!(same.0 == "Kea!" && same.1.iter().any(|b| b.title == "Weka 2"));

    // Deleted, and put into another folder.
    mac.on_disk(|s| {
        s.forget_page(1, "https://kea.nz/").unwrap();
        s.forget_bookmark(1, "https://weka.nz/", None).unwrap();
        s.hide_site(1, "weka.nz").unwrap();
    });
    mac.save(1, mark("https://weka.nz/", "Weka 2", t - 300, "Flightless"));
    mac.sync();
    let gone = laptop.sync();
    assert_eq!(gone.pages, [(1, "https://kea.nz/".to_owned(), None)]);
    assert_eq!(gone.bookmarks.len(), 2);
    assert_eq!(laptop.urls(1), ["https://weka.nz/"]);

    // Deleted here and visited again, while the other one visits it too.
    mac.on_disk(|s| s.forget_page(1, "https://weka.nz/").unwrap());
    mac.visit(1, "https://weka.nz/", "Weka", mac.now.get());
    mac.visit(1, "https://takahe.nz/", "Takahē", mac.now.get());
    mac.sync();
    laptop.sync();
    mac.sync();
    assert_eq!(mac.all(), laptop.all());
}

#[test]
fn profiles_find_each_other() {
    let server = Server::start();
    let mut mac = server.device(MAUI, "Home");
    mac.on_disk(|s| {
        s.change_profile(1, "Home", "teal", "account").unwrap();
        s.add_profile("Work", "work", "red", "").unwrap();
    });
    let t = mac.now.get();
    mac.save(1, mark("https://home.nz/", "Home", t, ""));
    mac.save(2, mark("https://work.nz/", "Work", t, ""));
    mac.sync();

    // An empty one, as every new browser has, takes the place of the first.
    let mut laptop = server.device(MAUI, "Personal");
    assert!(laptop.sync().profiles);
    assert_eq!(laptop.all(), mac.all());
    let ids = laptop.on_disk(|s| s.profiles().unwrap());
    assert_eq!(
        ids.iter().map(|p| (p.id, &p.name[..], &p.color[..])).collect::<Vec<_>>(),
        [(1, "Home", "teal"), (2, "Work", "red")]
    );
    assert!(ids[1].data != "work" && ids[1].data.len() == 36, "with site data of its own");

    // One with something in it stays its own, and comes to the others.
    let mut old = server.device(MAUI, "Boat");
    old.visit(1, "https://boat.nz/", "Boat", t);
    old.sync();
    assert!(mac.sync().profiles && laptop.sync().profiles);
    assert_eq!(mac.all().iter().map(|p| &p.0[..]).collect::<Vec<_>>(), ["Boat", "Home", "Work"]);
    assert_eq!(mac.all(), old.all());

    // A new name and color go around. A profile that is deleted is gone here only, and its id is used again.
    mac.on_disk(|s| s.change_profile(2, "Job", "red", "x").unwrap());
    laptop.on_disk(|s| {
        s.remove_profile(3).unwrap();
        s.forget_profile(3).unwrap();
        assert_eq!(s.add_profile("New", "new", "", "").unwrap().id, 3);
    });
    laptop.save(3, mark("https://new.nz/", "New", t, ""));
    mac.sync();
    laptop.sync();
    mac.sync();
    let names = |d: &Device| d.all().into_iter().map(|p| p.0).collect::<Vec<_>>();
    assert_eq!(
        (names(&mac), names(&laptop)),
        (["Boat", "Home", "Job", "New"].map(String::from).to_vec(), ["Home", "Job", "New"].map(String::from).to_vec())
    );
    assert_eq!(mac.all()[0].3.len(), 1, "what was in it is still there for the others");
}

#[test]
fn old_and_cleared_history() {
    let server = Server::start();
    let (mut mac, mut laptop) = (server.device(MAUI, "Home"), server.device(MAUI, "Home"));
    let t = mac.now.get();
    mac.visit(1, "https://old.nz/", "Old", t - (DAYS + 1) * DAY);
    mac.visit(1, "https://soon-old.nz/", "Soon", t - (DAYS - 1) * DAY);
    mac.on_disk(move |s| {
        for i in 0..300 {
            s.visit(1, &format!("https://many.nz/{i}"), "Many", t - 1000 + i).unwrap();
        }
    });
    mac.sync();
    laptop.sync();
    assert_eq!((mac.urls(1).len(), laptop.urls(1).len()), (302, 301));
    // Three days on, it is too old for the account, but stays on both.
    mac.now.add(3 * DAY);
    mac.sync();
    laptop.sync();
    assert!(laptop.urls(1).contains(&"https://soon-old.nz/".into()));
    assert_eq!(mac.records(), 301, "the pages and the profile");
    // Everything since. There are more than a few, so not even their ids stay.
    laptop.visit(1, "https://later.nz/", "Later", t + 3 * DAY);
    mac.on_disk(move |s| s.forget_pages(1, t - 1000, i64::MAX).unwrap());
    mac.sync();
    laptop.sync();
    mac.sync();
    assert_eq!(laptop.urls(1), ["https://later.nz/", "https://soon-old.nz/"]);
    assert_eq!(mac.urls(1), ["https://later.nz/", "https://old.nz/", "https://soon-old.nz/"]);
    assert_eq!(mac.records(), 2);
}

#[test]
fn parts_can_be_left_out_and_accounts_changed() {
    let server = Server::start();
    let (mut mac, mut laptop) = (server.device(MAUI, "Home"), server.device(MAUI, "Home"));
    let t = mac.now.get();
    let marks = Parts { bookmarks: true, history: false };
    mac.visit(1, "https://a.nz/", "A", t);
    mac.save(1, mark("https://a.nz/", "A", t, ""));
    laptop.visit(1, "https://a.nz/", "A", t);
    laptop.visit(1, "https://b.nz/", "B", t);
    mac.sync();
    assert_eq!(laptop.try_sync(marks).0.bookmarks.len(), 1);
    mac.sync();
    assert_eq!((mac.urls(1).len(), laptop.urls(1).len()), (1, 2));
    // Turned on, off, and on again. What was deleted in between comes back, and no visit counts twice.
    laptop.sync();
    laptop.visit(1, "https://a.nz/", "A", t + 1);
    laptop.sync();
    laptop.try_sync(marks).1.unwrap();
    laptop.on_disk(|s| s.forget_page(1, "https://b.nz/").unwrap());
    laptop.try_sync(marks).1.unwrap();
    laptop.sync();
    mac.sync();
    assert_eq!(mac.all(), laptop.all());
    assert_eq!((mac.urls(1).len(), mac.visits("https://a.nz/"), mac.visits("https://b.nz/")), (2, 2, 1));
    // Signed out and in again.
    let before = mac.all();
    laptop.on_disk(|s| forget(s).unwrap());
    laptop.sync();
    mac.sync();
    assert_eq!((mac.all(), laptop.all()), (before.clone(), before.clone()));

    // Another account does not learn what the first one was about, only what is here.
    let (other, _) = server.engine("hina@example.org", &mac.disk);
    mac.engine = Engine::new(mac.disk.clone(), other_client(&server), other.keys().clone());
    assert_eq!(mac.try_sync(ALL).1, Err(Error::Sync(sync_core::Error::Server(Problem::SignIn))), "not signed in");
    mac.engine = other;
    mac.sync();
    assert_eq!(mac.all(), before);
    assert_eq!(mac.engine.client().info().unwrap().records, 4);
}

fn other_client(server: &Server) -> Client<'static> {
    let address = server.address;
    Client::new(DeviceKey::new(), Box::new(move |path, body, signed| Ok(post(address, path, body, signed))))
}

struct Dice(u32);

impl Dice {
    fn roll(&mut self, sides: u32) -> u32 {
        self.0 = self.0.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (self.0 >> 10) % sides
    }
}

/// Something that a person does.
fn act(disk: &Disk, dice: &mut Dice, now: i64) {
    let (what, url, title) = (dice.roll(12), format!("https://{}.nz/", dice.roll(6)), dice.roll(4).to_string());
    let (folder, profile) = (["", "Birds"][dice.roll(2) as usize], i64::from(dice.roll(2)) + 1);
    let job = move |s: &mut Store| match what {
        0..5 => s.visit(profile, &url, if title == "0" { "" } else { &title }, now),
        5..8 => s.save_bookmark(profile, &mark(&url, &title, now, folder)),
        8 => s.forget_page(profile, &url),
        9 => s.forget_bookmark(profile, &url, Some(folder)),
        10 => s.forget_pages(profile, now - 100, i64::MAX).map(drop),
        _ => s.change_profile(profile, ["Home", "Work"][profile as usize - 1], &title, ""),
    };
    // Those that are not there yet have nothing.
    disk.ask(move |s| if s.profiles().unwrap().iter().any(|p| p.id == profile) { job(s) } else { Ok(()) })
        .unwrap()
        .unwrap();
}

#[test]
fn whatever_happens_all_end_with_the_same() {
    anything(7);
}

#[test]
fn whatever_else_happens_all_end_with_the_same() {
    anything(8);
}

#[test]
fn and_whatever_else_too() {
    anything(9);
}

fn anything(seed: u32) {
    let server = Server::start();
    let mut dice = Dice(seed);
    let mut devices: Vec<_> = (0..3).map(|_| server.device(MAUI, "Home")).collect();
    devices[0].on_disk(|s| s.add_profile("Work", "work", "", "").map(drop).unwrap());
    let (mut lost, mut came) = (0, 0);
    for round in 0..14 {
        for _ in 0..25 {
            let device = &mut devices[dice.roll(3) as usize];
            let now = device.now.add(7);
            if dice.roll(3) > 0 {
                act(&device.disk, &mut dice, now);
                continue;
            }
            // The network fails, and the person goes on while it is running.
            let (disk, mut inner) = (device.disk.clone(), Dice(dice.roll(1 << 20)));
            *device.weather.lock().unwrap() = Box::new(move |_| {
                if inner.roll(3) == 0 {
                    act(&disk, &mut inner, now);
                }
                [inner.roll(12) == 0, inner.roll(12) == 0]
            });
            let (changes, result) = device.try_sync(ALL);
            assert!(matches!(result, Ok(()) | Err(Error::Sync(sync_core::Error::Offline))), "{result:?}");
            lost += u32::from(result.is_err());
            came += changes.bookmarks.len() + changes.pages.len();
            *device.weather.lock().unwrap() = Box::new(|_| [false; 2]);
        }
        for _ in 0..3 {
            devices.iter_mut().for_each(|d| drop(d.sync()));
        }
        let all: Vec<_> = devices.iter_mut().map(|d| d.sync().is_empty().then(|| d.all())).collect();
        assert!(all[0].as_ref().is_some_and(|a| a.len() == 2), "round {round}");
        assert_eq!((&all[0], &all[0]), (&all[1], &all[2]), "round {round}");
    }
    assert!(lost > 10 && came > 100, "{lost} {came}");
}

/// `cargo test --release -p browser-sync -- --ignored --nocapture`
#[test]
#[ignore = "only to measure"]
fn how_long_a_large_history_takes() {
    let server = Server::start();
    let (mut mac, mut laptop) = (server.device(MAUI, "Home"), server.device(MAUI, "Home"));
    let t = mac.now.get();
    let pages: Vec<Page> = (0..50_000)
        .map(|i| Page {
            url: format!("https://example-{}.nz/articles/2026/{i}/about-something", i % 700),
            title: format!("Article {i} about something – Example {}", i % 700),
            visits: 1 + i % 5,
            last_visit: t - i64::from(i) * 100,
        })
        .collect();
    mac.on_disk(move |s| s.import(1, &pages, &[]).unwrap());
    let time = |what: &str, device: &mut Device| {
        let start = Instant::now();
        device.try_sync(ALL).1.unwrap();
        println!("{what}: {:?}", start.elapsed());
    };
    time("first device", &mut mac);
    time("second device", &mut laptop);
    time("nothing new", &mut mac);
    mac.visit(1, "https://a.nz/", "A", t);
    time("one visit", &mut mac);
    time("and there", &mut laptop);
    time("one more", &mut laptop);
    assert_eq!(mac.all(), laptop.all());
}
