# Monitor status check

The completeness bits in mode 01 PID 01 are inverted — a set bit means the test has *not* finished — and
getting that backwards would turn "still running" into "passed". These cases pin it down, along with the
petrol/diesel split in bytes C and D and the fact that PID 41 carries no warning-light state.

There is no test target in the project yet, so this runs on its own:

    cd tools/readiness-check
    swiftc -O stub.swift ../../OpenCar/Core/../../OpenCar/Core/Readiness.swift main.swift -o rtest && ./rtest
