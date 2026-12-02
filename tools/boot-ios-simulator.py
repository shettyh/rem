import subprocess
import sys


def run_simctl(*args, timeout=180, check=True):
    return subprocess.run(["xcrun", "simctl", *args], timeout=timeout, check=check)


def boot_simulator(udid):
    for attempt in range(2):
        try:
            # A simulator that is already booted makes `boot` return nonzero.
            run_simctl("boot", udid, check=False)
            run_simctl("bootstatus", udid)
            return
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            print(f"Simulator boot attempt {attempt + 1} failed: {error}", file=sys.stderr, flush=True)
            if attempt == 1:
                raise
            print("Shutting down and erasing simulator before retrying.", flush=True)
            run_simctl("shutdown", udid, timeout=60, check=False)
            run_simctl("erase", udid, timeout=60)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(f"Usage: {sys.argv[0]} SIMULATOR_UDID")
    try:
        boot_simulator(sys.argv[1])
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        sys.exit(f"Simulator recovery failed: {error}")
