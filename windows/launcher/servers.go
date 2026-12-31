package main

// Horizon uses uncompressed Java NBT. Keep every unedited tag byte-for-byte,
// including hidden quick-play entries, icons, pack policy and future fields.
import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf16"
	"unicode/utf8"
)

type Server struct{ Name, Address string }

func validHost(address string) bool {
	if len(address) > 255 || address == "" || strings.ContainsAny(address, "\\/#?@\"") || strings.IndexFunc(address, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) >= 0 {
		return false
	}
	if !strings.Contains(address, ":") {
		return true
	}
	if net.ParseIP(address) != nil {
		return true
	}
	host, p, e := net.SplitHostPort(address)
	v, err := strconv.Atoi(p)
	return e == nil && host != "" && err == nil && v > 0 && v <= 65535
}

var badNBT = errors.New("Invalid or unsupported server list. Original file preserved")

type cursor struct {
	data []byte
	i    int
	bad  bool
}

func (c *cursor) take(n int) []byte {
	if c.bad || n < 0 || len(c.data)-c.i < n {
		c.bad = true
		return nil
	}
	c.i += n
	return c.data[c.i-n : c.i]
}
func (c *cursor) num(n int) int {
	v := 0
	for _, b := range c.take(n) {
		v = v*256 + int(b)
	}
	return v
}
func (c *cursor) text() string {
	b := c.take(c.num(2))
	if utf8.Valid(b) {
		return string(b)
	}
	// Modified UTF-8 encodes supplementary code points as surrogate pairs.
	var units []uint16
	for len(b) > 0 {
		if len(b) >= 3 && b[0] == 0xed && b[1] >= 0xa0 {
			units = append(units, 0xd000|uint16(b[1]&63)<<6|uint16(b[2]&63))
			b = b[3:]
		} else {
			r, n := utf8.DecodeRune(b)
			units = append(units, uint16(r))
			b = b[n:]
		}
	}
	return string(utf16.Decode(units))
}
func (c *cursor) skip(t, depth int) {
	if c.bad || depth > 32 {
		c.bad = true
		return
	}
	switch t {
	case 1, 2, 3, 4, 5, 6:
		c.take([]int{0, 1, 2, 4, 8, 4, 8}[t])
	case 7, 11, 12:
		c.take(c.num(4) * map[int]int{7: 1, 11: 4, 12: 8}[t])
	case 8:
		c.take(c.num(2))
	case 9:
		typ, n := c.num(1), c.num(4)
		if n > len(c.data)-c.i {
			c.bad = true
			return
		}
		for j := 0; j < n && !c.bad; j++ {
			c.skip(typ, depth+1)
		}
	case 10:
		for {
			typ := c.num(1)
			if typ == 0 {
				break
			}
			c.take(c.num(2))
			c.skip(typ, depth+1)
		}
	default:
		c.bad = true
	}
}
func nbtString(b *bytes.Buffer, s string) {
	var enc []byte
	for _, u := range utf16.Encode([]rune(s)) {
		if u >= 0xd800 && u <= 0xdfff {
			enc = append(enc, 0xed, 0x80|byte(u>>6)&63, 0x80|byte(u)&63)
		} else {
			enc = utf8.AppendRune(enc, rune(u))
		}
	}
	binary.Write(b, binary.BigEndian, uint16(len(enc)))
	b.Write(enc)
}
func serverTag(s Server, extra []byte) []byte {
	b := new(bytes.Buffer)
	b.WriteByte(8)
	nbtString(b, "name")
	nbtString(b, s.Name)
	b.WriteByte(8)
	nbtString(b, "ip")
	nbtString(b, s.Address)
	b.Write(extra)
	b.WriteByte(0)
	return b.Bytes()
}
func parseServers(data []byte, r *Request) ([]Server, []byte, error) {
	if len(data) == 0 {
		return nil, nil, badNBT
	}
	c := cursor{data: data}
	if c.num(1) != 10 {
		return nil, nil, badNBT
	}
	c.text()
	var servers []Server
	var result bytes.Buffer
	found, changed := false, false
	for {
		t := c.num(1)
		if t == 0 {
			break
		}
		key := c.text()
		if key != "servers" {
			c.skip(t, 0)
			continue
		}
		if found || t != 9 {
			return nil, nil, badNBT
		}
		found = true
		before := c.i
		typ, n := c.num(1), c.num(4)
		if n > 100000 || typ != 10 && !(typ == 0 && n == 0) {
			return nil, nil, badNBT
		}
		var rows [][]byte
		for j := 0; j < n && !c.bad; j++ {
			start := c.i
			var s Server
			hidden := false
			var extra []byte
			for {
				at := c.i
				kind := c.num(1)
				if kind == 0 {
					break
				}
				k := c.text()
				switch {
				case kind == 8 && k == "ip":
					s.Address = c.text()
				case kind == 8 && k == "name":
					s.Name = c.text()
				default:
					if k == "hidden" && kind >= 1 && kind <= 4 {
						hidden = c.num(1<<(kind-1)) != 0
					} else {
						c.skip(kind, 0)
					}
					extra = append(extra, data[at:c.i]...)
				}
			}
			if c.bad {
				return nil, nil, badNBT
			}
			raw := data[start:c.i]
			if !hidden && s.Address != "" {
				servers = append(servers, s)
				if r != nil {
					if r.Action != "forget" && strings.EqualFold(s.Address, r.Address) && !(r.Action == "edit" && s.Address == r.Previous) {
						return nil, nil, errors.New("That address is already saved")
					}
					if r.Action != "add" && s.Address == r.Previous && !changed {
						changed = true
						if r.Action == "forget" {
							continue
						}
						// Never carry consent from one server over to a different host.
						if s.Address != r.Address {
							extra = nil
						}
						raw = serverTag(Server{r.Name, r.Address}, extra)
					}
				}
			}
			rows = append(rows, raw)
		}
		if r != nil && r.Action == "add" {
			rows = append(rows, serverTag(Server{r.Name, r.Address}, nil))
			changed = true
		}
		result.Write(data[:before])
		result.WriteByte(10)
		binary.Write(&result, binary.BigEndian, uint32(len(rows)))
		for _, row := range rows {
			result.Write(row)
		}
		result.Write(data[c.i:])
	}
	if c.bad || !found || c.i != len(data) {
		return nil, nil, badNBT
	}
	if r != nil && !changed {
		return nil, nil, errors.New("The server list changed. Refresh and try again")
	}
	return servers, result.Bytes(), nil
}
func (a *App) servers(r *Request) ([]Server, error) {
	if r != nil && r.Action != "forget" {
		r.Name = strings.TrimSpace(r.Name)
		r.Address = strings.TrimSpace(r.Address)
		if r.Name == "" || len(r.Name) > 256 || strings.IndexFunc(r.Name, unicode.IsControl) >= 0 || !validHost(r.Address) {
			return nil, fmt.Errorf("Enter a name and a host with an optional port")
		}
	}
	p := a.path("servers.dat")
	info, e := os.Stat(p)
	if e == nil && info.Size() > 32<<20 {
		return nil, badNBT
	}
	data, e := os.ReadFile(p)
	missing := os.IsNotExist(e)
	if missing {
		data = []byte("\x0a\x00\x00\x09\x00\x07servers\x0a\x00\x00\x00\x00\x00")
	} else if e != nil {
		return nil, e
	}
	list, b, e := parseServers(data, r)
	if r == nil || e != nil {
		return list, e
	}
	if !missing {
		if err := write(a.private("servers.dat.bak"), data); err != nil {
			return nil, err
		}
	}
	return list, write(p, b)
}
