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
    if keep {
        log::info!("{kept} of {} threads kept on the fast cores {cores:?}", threads.len());
    } else {
        log::info!("{kept} of {} threads free to run on any core", threads.len());
    }
}

#[cfg(not(any(target_os = "android", target_os = "linux")))]
pub fn keep_on_big(_keep: bool) {}
