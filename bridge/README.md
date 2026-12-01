# C bridge

`include/` is reserved for the public C headers imported by Swift. Keep cgo
entry points inside the Go module, under `backend/cmd/nestworth-bridge/`,
so they can call the backend's internal packages.

The first ABI implementation should document how calls are versioned, how
inputs and outputs are represented, how ownership and errors cross the
boundary, and which calls can run concurrently. Keep generated cgo headers
and compiled libraries in the build output directory.
