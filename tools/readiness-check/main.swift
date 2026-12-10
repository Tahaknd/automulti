func check(_ name: String, _ ok: Bool) {
    print((ok ? "  ok   " : "  FAIL ") + name)
    if !ok { failures += 1 }
}
var failures = 0

// Petrol, MIL off, no stored faults, every common monitor supported and complete,
// catalyst + O2 + EGR supported, evap incomplete.
//   A = 0x00                  MIL off, 0 faults
//   B = 0b0000_0111 = 0x07    misfire/fuel/components supported, all complete, spark
//   C = 0b1110_0101 = 0xE5    catalyst(0), evap(2), O2(5), O2 heater(6), EGR(7)
//   D = 0b0000_0100 = 0x04    evap not complete
let petrol = try! MonitorStatus(data: [0x00, 0x07, 0xE5, 0x04], sinceCleared: true)
print("petrol, one monitor still running")
check("MIL off", petrol.milOn == false)
check("no stored faults", petrol.storedFaultCount == 0)
check("spark ignition", petrol.ignition == .spark)
check("supported = 8 total", petrol.supported.count == 8)
check("exactly evap incomplete", petrol.incomplete.map(\.key) == ["MON_EVAP"])
check("catalyst complete", petrol.monitors.first { $0.key == "MON_CATALYST" }?.complete == true)
check("secondary air unsupported", petrol.monitors.first { $0.key == "MON_SECONDARY_AIR" }?.supported == false)
check("no diesel monitors", !petrol.monitors.contains { $0.key == "MON_PM_FILTER" })

// Petrol, MIL on with 3 stored faults, misfire monitor incomplete.
//   A = 0b1000_0011 = 0x83
//   B = 0b0001_0111 = 0x17    all three supported; bit4 set = misfire NOT complete
let lamp = try! MonitorStatus(data: [0x83, 0x17, 0x00, 0x00], sinceCleared: true)
print("petrol, warning light on")
check("MIL on", lamp.milOn == true)
check("3 stored faults", lamp.storedFaultCount == 3)
check("misfire incomplete", lamp.incomplete.map(\.key) == ["MON_MISFIRE"])
check("fuel system complete", lamp.monitors.first { $0.key == "MON_FUEL_SYSTEM" }?.complete == true)

// Diesel: B bit3 set selects the compression-ignition monitor set.
//   B = 0b0000_1111 = 0x0F    three common supported + compression flag
//   C = 0b1100_1011 = 0xCB    NMHC(0), NOx(1), boost(3), PM(6), EGR/VVT(7)
//   D = 0b0100_0000 = 0x40    PM filter not complete
let diesel = try! MonitorStatus(data: [0x00, 0x0F, 0xCB, 0x40], sinceCleared: true)
print("diesel")
check("compression ignition", diesel.ignition == .compression)
check("PM filter present", diesel.monitors.contains { $0.key == "MON_PM_FILTER" })
check("catalyst absent on diesel", !diesel.monitors.contains { $0.key == "MON_CATALYST" })
check("PM filter incomplete", diesel.incomplete.map(\.key) == ["MON_PM_FILTER"])
check("NOx complete", diesel.monitors.first { $0.key == "MON_NOX_AFTERTREATMENT" }?.complete == true)

// Spark bit 4 is the gasoline particulate filter (the data package's reading of PID 01).
//   C = 0b0001_0001 = 0x11    catalyst(0), GPF(4)
//   D = 0b0001_0000 = 0x10    GPF not complete
let gpf = try! MonitorStatus(data: [0x00, 0x07, 0x11, 0x10], sinceCleared: true)
print("petrol with a particulate filter")
check("GPF present and incomplete", gpf.incomplete.map(\.key) == ["MON_GPF"])
// A monitor the vehicle does not have is not a completed one.
check("unsupported is not complete", petrol.monitors.first { $0.key == "MON_SECONDARY_AIR" }?.complete == false)

// PID 41 carries no lamp state and no count.
let cycle = try! MonitorStatus(data: [0xFF, 0x07, 0xE5, 0x04], sinceCleared: false)
print("this drive cycle (PID 41)")
check("no MIL state", cycle.milOn == nil)
check("no fault count", cycle.storedFaultCount == nil)
check("monitors still decoded", cycle.incomplete.map(\.key) == ["MON_EVAP"])

// Short answers are refused rather than guessed at.
print("bad input")
var threw = false
do { _ = try MonitorStatus(data: [0x00, 0x07], sinceCleared: true) } catch { threw = true }
check("three bytes rejected", threw)

print(failures == 0 ? "\nall passed" : "\n\(failures) FAILED")
