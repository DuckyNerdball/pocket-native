//! which of the process's threads are whose, and keeping the busy ones on a
//! phone's fast cores: the scheduler moves a thread that waits a lot, as the
//! game's does on the GPU's, down to the slow cores, where its next frame
//! starts late.

/// the ids of the process's threads with one of these names.
pub fn threads_named(names: &[&str]) -> Vec<i32> {
    let mut found = Vec::new();
    for task in std::fs::read_dir("/proc/self/task").into_iter().flatten().flatten() {
        let Ok(name) = std::fs::read_to_string(task.path().join("comm")) else { continue };
        if names.contains(&name.trim()) {
            found.extend(task.file_name().to_string_lossy().parse::<i32>().ok());
        }
    }
    found
}

/// each core's top clock, from the system, none where it says nothing.
fn clocks() -> Vec<(usize, u64)> {
    (0..64usize)
        .filter_map(|core| {
            let text = std::fs::read_to_string(format!("/sys/devices/system/cpu/cpu{core}/cpufreq/cpuinfo_max_freq")).ok()?;
            Some((core, text.trim().parse().ok()?))
        })
        .collect()
}

/// keeps the game's, the GPU's and the renderer's threads on every core
/// faster than the slowest ones, or lets them go anywhere again. nothing
/// where the cores are all alike or the system does not say.
#[cfg(any(target_os = "android", target_os = "linux"))]
pub fn keep_on_big(keep: bool) {
    let clocks = clocks();
    let Some(slowest) = clocks.iter().map(|&(_, clock)| clock).min() else { return };
    let big: Vec<usize> = clocks.iter().filter(|&&(_, clock)| clock > slowest).map(|&(core, _)| core).collect();
    if big.is_empty() {
        return;
    }
    let cores: Vec<usize> = if keep { big } else { clocks.iter().map(|&(core, _)| core).collect() };
    let threads = threads_named(&["game", "gles", "gpu"]);
    // SAFETY: a set of cores the system named, for threads of this process
    let kept = unsafe {
        let mut set: libc::cpu_set_t = std::mem::zeroed();
        libc::CPU_ZERO(&mut set);
        for &core in &cores {
            libc::CPU_SET(core, &mut set);
        }
        threads.iter().filter(|&&thread| libc::sched_setaffinity(thread, std::mem::size_of::<libc::cpu_set_t>(), &set) == 0).count()
    };
    // said once for each outcome: this runs again at every change of a setting
    static SAID: std::sync::Mutex<Option<(bool, usize, usize)>> = std::sync::Mutex::new(None);
    let now = Some((keep, kept, threads.len()));
    let mut said = SAID.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    if *said == now {
        return;
    }
    *said = now;
    if keep {
        log::info!("{kept} of {} threads kept on the fast cores {cores:?}", threads.len());
    } else {
        log::info!("{kept} of {} threads free to run on any core", threads.len());
    }
}

#[cfg(not(any(target_os = "android", target_os = "linux")))]
pub fn keep_on_big(_keep: bool) {}

/// where the busy threads are and how fast their cores run, for the log:
/// a thread on a slow core or a core held under its top clock is a slow game.
pub fn report() -> String {
    let clocks = clocks();
    let mut parts = Vec::new();
    for name in ["game", "gles", "gpu"] {
        // the first by that name: the game's other cores' threads share its
        if let Some(thread) = threads_named(&[name]).into_iter().min() {
            let stat = std::fs::read_to_string(format!("/proc/self/task/{thread}/stat")).unwrap_or_default();
            // the fields after the name, which may hold spaces: the core is the 39th of the line
            let core = stat.rsplit_once(')').and_then(|(_, rest)| rest.split_whitespace().nth(36)).and_then(|core| core.parse::<usize>().ok());
            let Some(core) = core else { continue };
            let now = std::fs::read_to_string(format!("/sys/devices/system/cpu/cpu{core}/cpufreq/scaling_cur_freq"))
                .ok()
                .and_then(|text| text.trim().parse::<u64>().ok());
            let top = clocks.iter().find(|&&(c, _)| c == core).map(|&(_, clock)| clock);
            match (now, top) {
                (Some(now), Some(top)) => parts.push(format!("{name} on core {core} at {} of {} MHz", now / 1000, top / 1000)),
                _ => parts.push(format!("{name} on core {core}")),
            }
        }
    }
    let heat = (0..40)
        .filter_map(|zone| std::fs::read_to_string(format!("/sys/class/thermal/thermal_zone{zone}/temp")).ok()?.trim().parse::<i64>().ok())
        .filter(|&temp| (20_000..130_000).contains(&temp))
        .max();
    if let Some(heat) = heat {
        parts.push(format!("hottest sensor {} C", heat / 1000));
    }
    if parts.is_empty() { "nothing the system would say".to_owned() } else { parts.join(", ") }
}
