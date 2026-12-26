//! Writes to the store on a thread of its own, in order, so that the app never waits for the disk.

use crate::store::Store;
use std::{
    sync::{
        Arc, Mutex, PoisonError,
        mpsc::{Sender, channel},
    },
    thread::{JoinHandle, spawn},
};

type Job = Box<dyn FnOnce(&mut Store) + Send>;

pub struct Disk {
    jobs: Option<Sender<Job>>,
    thread: Option<JoinHandle<()>>,
    error: Arc<Mutex<Option<String>>>,
}

impl Disk {
    pub fn new(mut store: Store) -> Self {
        let (jobs, queue) = channel::<Job>();
        let thread = spawn(move || {
            for job in queue {
                job(&mut store);
            }
        });
        Self { jobs: Some(jobs), thread: Some(thread), error: Arc::default() }
    }

    /// Does this after everything that was asked for before.
    pub fn run(&self, job: impl FnOnce(&mut Store) -> rusqlite::Result<()> + Send + 'static) {
        let error = Arc::clone(&self.error);
        let job: Job = Box::new(move |store| {
            if let Err(e) = job(store) {
                *error.lock().unwrap_or_else(PoisonError::into_inner) = Some(e.to_string());
            }
        });
        // Only fails when the thread is gone, and then there is no store left to write to.
        if let Some(jobs) = &self.jobs {
            let _ = jobs.send(job);
        }
    }

    /// Does this after everything that was asked for before, and waits for the answer. None if there is no store.
    pub fn ask<T: Send + 'static>(&self, job: impl FnOnce(&mut Store) -> T + Send + 'static) -> Option<T> {
        let (done, wait) = channel();
        self.run(move |store| {
            let _ = done.send(job(store));
            Ok(())
        });
        wait.recv().ok()
    }

    /// Waits until everything asked for so far is on disk. For quitting.
    pub fn flush(&self) {
        self.ask(|_| ());
    }

    /// What went wrong last, once.
    pub fn take_error(&self) -> Option<String> {
        self.error.lock().unwrap_or_else(PoisonError::into_inner).take()
    }
}

impl Drop for Disk {
    fn drop(&mut self) {
        self.jobs = None;
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{thread::sleep, time::Duration};

    #[test]
    fn jobs_run_in_order_and_flush_waits_for_them() {
        let disk = Disk::new(Store::in_memory().unwrap());
        let seen = Arc::new(Mutex::new(Vec::new()));
        for i in 0..20 {
            let seen = Arc::clone(&seen);
            disk.run(move |_| {
                sleep(Duration::from_millis(1));
                seen.lock().unwrap().push(i);
                Ok(())
            });
        }
        disk.flush();
        assert_eq!(*seen.lock().unwrap(), (0..20).collect::<Vec<_>>());
    }

    #[test]
    fn a_failure_is_reported_once_and_the_rest_goes_on() {
        let disk = Disk::new(Store::in_memory().unwrap());
        disk.run(|_| Err(rusqlite::Error::InvalidQuery));
        disk.run(|store| store.visit(1, "https://a.nz/", "", 1));
        disk.flush();
        assert!(disk.take_error().is_some());
        assert!(disk.take_error().is_none());
    }
}
