// Saush's interactive file browser uses the local OpenSSH client for authentication.
package main

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path"
	"sort"
	"strconv"
	"strings"

	"github.com/pkg/sftp"
	"golang.org/x/term"
)

func transfer(c *sftp.Client, dir, download string) error {
	stage, err := os.MkdirTemp("", "saush-files-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	if download == "" {
		if err = os.WriteFile("/proc/ish/pick-file", []byte(stage), 0200); err != nil {
			return err
		}
		files, err := os.ReadDir(stage)
		if err != nil {
			return err
		}
		if len(files) != 1 {
			return fmt.Errorf("select one file")
		}
		name := files[0].Name()
		src, err := os.Open(path.Join(stage, name))
		if err != nil {
			return err
		}
		defer src.Close()
		dest := path.Join(dir, name)
		out, err := c.OpenFile(dest, os.O_CREATE|os.O_EXCL|os.O_WRONLY)
		if err != nil {
			return err
		}
		_, err = io.Copy(out, src)
		closeErr := out.Close()
		if err == nil {
			err = closeErr
		}
		if err != nil {
			c.Remove(dest)
		}
		return err
	}
	src, err := c.Open(path.Join(dir, download))
	if err != nil {
		return err
	}
	defer src.Close()
	local := path.Join(stage, download)
	out, err := os.Create(local)
	if err != nil {
		return err
	}
	_, err = io.Copy(out, src)
	closeErr := out.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.WriteFile("/proc/ish/share-file", []byte(local), 0200)
}

// Only change terminal mode at the menu. SSH authentication and file
// transfers retain the terminal settings they started with.
func readChoice(input *bufio.Reader) (string, error) {
	fd := int(os.Stdin.Fd())
	if !term.IsTerminal(fd) {
		line, err := input.ReadString('\n')
		if err == io.EOF && len(line) > 0 {
			err = nil
		}
		return strings.TrimSpace(line), err
	}
	state, err := term.MakeRaw(fd)
	if err != nil {
		return "", err
	}
	defer term.Restore(fd, state)
	var choice []byte
	for {
		b, err := input.ReadByte()
		if err != nil {
			return "", err
		}
		switch b {
		case 'q', 'Q', 3, 4:
			fmt.Print("\r\n")
			return "q", nil
		case '\r', '\n':
			fmt.Print("\r\n")
			return string(choice), nil
		case 8, 127:
			if len(choice) > 0 {
				choice = choice[:len(choice)-1]
				fmt.Print("\b \b")
			}
		default:
			if (b >= '0' && b <= '9' || b == '.' || b == 'u') && len(choice) < 12 {
				choice = append(choice, b)
				fmt.Printf("%c", b)
			}
		}
	}
}

func browse(c *sftp.Client) error {
	dir, err := c.Getwd()
	if err != nil {
		return err
	}
	input := bufio.NewReader(os.Stdin)
	for {
		entries, err := c.ReadDir(dir)
		if err != nil {
			return err
		}
		sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })
		fmt.Printf("\nRemote folder %s\n", strconv.QuoteToASCII(dir))
		for i, f := range entries {
			suffix := ""
			if f.IsDir() {
				suffix = "/"
			}
			fmt.Printf("%d  %s%s\n", i+1, strconv.QuoteToASCII(f.Name()), suffix)
		}
		fmt.Print("Number: open folder or export file | u: upload | ..: parent | q: quit\n> ")
		answer, err := readChoice(input)
		if err == io.EOF {
			return nil
		}
		if err != nil {
			return err
		}
		switch answer {
		case "q":
			return nil
		case "..":
			dir = path.Dir(dir)
			continue
		case "u":
			err = transfer(c, dir, "")
		default:
			i, e := strconv.Atoi(answer)
			if e != nil || i < 1 || i > len(entries) {
				continue
			}
			f := entries[i-1]
			n := f.Name()
			if n == "." || n == ".." || path.Base(n) != n || n == "" {
				continue
			}
			if f.IsDir() {
				dir = path.Join(dir, n)
				continue
			}
			if !f.Mode().IsRegular() {
				fmt.Println("Choose a regular file.")
				continue
			}
			err = transfer(c, dir, n)
		}
		if err != nil {
			fmt.Printf("Transfer: %s\n", strconv.QuoteToASCII(err.Error()))
		}
	}
}
func run() error {
	if len(os.Args) != 2 {
		return fmt.Errorf("usage: sftp-browser HOST")
	}
	cmd := exec.Command("ssh", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3", "-s", "--", os.Args[1], "sftp")
	cmd.Stderr = os.Stderr
	in, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err = cmd.Start(); err != nil {
		return err
	}
	client, err := sftp.NewClientPipe(out, in)
	if err == nil {
		err = browse(client)
		// No more requests are pending. Reap even an unresponsive SSH transport.
		_ = cmd.Process.Kill()
		client.Close()
	}
	if client == nil {
		_ = cmd.Process.Kill()
	}
	in.Close()
	out.Close()
	// The browser reports SFTP errors itself. Some servers omit an SSH exit
	// status when the client intentionally closes the subsystem.
	_ = cmd.Wait()
	return err
}
func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, strconv.QuoteToASCII(err.Error()))
		os.Exit(1)
	}
}
