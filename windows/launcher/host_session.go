package main

import (
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"regexp"
	"slices"
	"strings"
	"sync"
)

type HostStatus struct {
	ID, Problem             string
	Active, Ready, Stopping bool
	Addresses               []string
}

// Only the launcher's serialized worker replaces a session. The child output
// reader and reaper update its status, never holding the lock over file or pipe I/O.
type hostSession struct {
	mu     sync.Mutex
	status HostStatus
	input  io.WriteCloser
	log    *os.File
	tail   string
	done   chan struct{}
}

func (a *App) hostStatus() HostStatus {
	if a.host == nil {
		return HostStatus{}
	}
	a.host.mu.Lock()
	defer a.host.mu.Unlock()
	return a.host.status
}

func (s *hostSession) Write(b []byte) (int, error) {
	// os/exec uses one writer for both streams. Retain enough to match a
	// readiness line even if a pipe read splits it in two.
	text := s.tail + string(b)
	if strings.Contains(text, "[Server thread/INFO]: Done (") && strings.Contains(text, ")! For help, type \"help\"") {
		s.mu.Lock()
		s.status.Ready = !s.status.Stopping
		s.mu.Unlock()
	}
	s.tail = text[max(0, len(text)-256):]
	return s.log.Write(b)
}

func hostAddresses(port int) []string {
	var result []string
	addrs, _ := net.InterfaceAddrs()
	for _, addr := range addrs {
		if n, ok := addr.(*net.IPNet); ok && n.IP.To4() != nil && n.IP.IsPrivate() {
			result = append(result, fmt.Sprintf("%s:%d", n.IP, port))
		}
	}
	slices.Sort(result)
	return result
}

func (a *App) startHost(h Hosted) error {
	if a.hostStatus().Active {
		return errors.New("Stop the active server first")
	}
	res := a.resources()
	if res == "" {
		return errors.New("Prepare Horizon 26.4 on Play before hosting")
	}
	dir := a.hostDir(h.ID)
	if err := write(join(dir, "server.properties"), h.Config.properties()); err != nil {
		return err
	}
	f, err := os.Create(join(dir, "rustcraft-server.log"))
	if err != nil {
		return err
	}
	status := HostStatus{ID: h.ID, Active: true}
	if h.Config.Access != "local" {
		status.Addresses = hostAddresses(h.Config.Port)
	}
	cmd := exec.Command(a.program("horizon-client.exe"), "--resources", res, "--dedicated", "--nogui")
	cmd.Dir = dir
	parallel := "0"
	if h.Config.Parallel {
		parallel = "1"
	}
	cmd.Env = append(cmd.Environ(), "HORIZON_HOME="+dir, "HORIZON_NO_AUDIO=1", "RUSTCRAFT_SUITE_MIC=0", "HORIZON_PARALLEL_TICK="+parallel)
	a.setupCmd(cmd)
	input, err := cmd.StdinPipe()
	if err != nil {
		f.Close()
		return err
	}
	s := &hostSession{input: input, log: f, status: status, done: make(chan struct{})}
	cmd.Stdout, cmd.Stderr = s, s
	if err = cmd.Start(); err != nil {
		input.Close()
		f.Close()
		return fmt.Errorf("Could not start Horizon server: %w", err)
	}
	a.host = s
	go func() {
		defer close(s.done)
		err := cmd.Wait()
		f.Close()
		s.mu.Lock()
		defer s.mu.Unlock()
		s.status = HostStatus{ID: h.ID}
		if err != nil {
			s.status.Problem = fmt.Sprintf("Horizon stopped (%v). Check the server log.", err)
		}
	}()
	return nil
}

func (a *App) stopHost() error {
	s := a.host
	s.mu.Lock()
	if !s.status.Active || s.status.Stopping {
		s.mu.Unlock()
		return nil
	}
	s.status.Stopping = true
	s.status.Ready = false
	s.mu.Unlock()
	_, err := io.WriteString(s.input, "stop\n")
	if err != nil {
		s.mu.Lock()
		s.status.Stopping = false
		s.mu.Unlock()
	}
	return err
}

func (a *App) shutdownHost() {
	if a.host != nil {
		_ = a.stopHost()
		<-a.host.done
	}
}

func hostLog(dir string) (string, error) {
	f, err := os.Open(join(dir, "rustcraft-server.log"))
	if os.IsNotExist(err) {
		return "Start the server to see its log.", nil
	}
	if err != nil {
		return "", err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return "", err
	}
	const limit = 64 << 10
	b, err := io.ReadAll(io.NewSectionReader(f, max(0, info.Size()-limit), limit))
	return string(b), err
}

var playerName = regexp.MustCompile("^[a-zA-Z0-9_]{1,16}$")

func (a *App) hostAction(r Request) (any, error) {
	h, err := a.readHost(r.Name)
	if err != nil {
		return nil, err
	}
	dir := a.hostDir(h.ID)
	switch r.Action {
	case "hostFolder":
		return nil, a.open(dir)
	case "hostLog":
		return hostLog(dir)
	case "startHost":
		return nil, a.startHost(h)
	}
	st := a.hostStatus()
	if st.ID != h.ID || !st.Active {
		return nil, errors.New("Server is not running")
	}
	if r.Action == "stopHost" {
		return nil, a.stopHost()
	}
	if !st.Ready || st.Stopping {
		return nil, errors.New("Wait until the server is ready")
	}
	if r.Action == "hostWhitelist" {
		if (r.Kind != "add" && r.Kind != "remove") || !playerName.MatchString(r.Profile) {
			return nil, errors.New("Enter a valid player name")
		}
		_, err := fmt.Fprintf(a.host.input, "whitelist %s %s\n", r.Kind, r.Profile)
		return nil, err
	}
	if r.Action != "joinHost" || h.Config.Access == "online" {
		return nil, errors.New("Use a signed-in client for verified accounts")
	}
	player := &App{root: join(dir, "player"), programs: a.program(""), setupCmd: a.setupCmd, progress: a.progress, gameRunning: a.gameRunning, config: a.config}
	if err := os.MkdirAll(player.private(), 0700); err != nil {
		return nil, err
	}
	return nil, player.playWithResources(Request{Address: fmt.Sprintf("127.0.0.1:%d", h.Config.Port)}, a.resources())
}
