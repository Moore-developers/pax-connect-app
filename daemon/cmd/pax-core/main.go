package main

import "pax-connect/daemon/internal/entrypoints"

var version = "dev"

func main() {
	entrypoints.RunCore(version)
}
