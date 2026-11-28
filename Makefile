# Cinema follows the service-project convention: `build` makes the `cinema`
# executable, `install` puts it in ~/.local/bin, the config template in
# ~/.config/cinema/ and the env file (secrets) where you choose, `uninstall`
# removes the executable, `clean` the build. No systemd unit is created or
# restarted: ServiceMan tracks the service and restarts it when
# ~/.local/bin/cinema changes, which every install does.
#
# The executable is a small launcher for an Erlang/Elixir release, which is
# installed in ~/.local/lib/cinema/<build id>/ (the previous one is kept).

BIN         := cinema
PREFIX      ?= $(HOME)/.local
BINDIR      := $(PREFIX)/bin
LIBDIR      := $(PREFIX)/lib/$(BIN)
CONFIG_HOME := $(or $(XDG_CONFIG_HOME),$(HOME)/.config)
CONFIG_DIR  := $(CONFIG_HOME)/$(BIN)
CONFIG      := $(CONFIG_DIR)/config.json
TEMPLATE    := config.template.json
ENV_EXAMPLE := .env.example
RELEASE     := _build/prod/rel/$(BIN)
BUILD_ID    := $(shell date +%Y%m%d-%H%M%S)

# Bold headings only when writing to a terminal.
B := $(shell [ -t 1 ] && tput bold 2>/dev/null)
N := $(shell [ -t 1 ] && tput sgr0 2>/dev/null)

build:
	@# deps.get runs alone: Hex keeps fetching its registry in the background,
	@# and a task chained after it in the same `mix do` drops Hex from the code
	@# path, so a slow fetch crashes with :mix_hex_registry "not available".
	MIX_ENV=prod mix deps.get --only prod
	MIX_ENV=prod mix do assets.setup + compile + assets.deploy + release --overwrite --quiet
	MIX_ENV=prod mix phx.digest.clean --all
	@sed -e 's|@RELEASE@|$(CURDIR)/$(RELEASE)|' -e 's|@BUILD@|$(BUILD_ID), development|' rel/launcher.sh.in > $(BIN)
	@chmod 755 $(BIN)
	@echo "built ./$(BIN)"

install: build
	@set -e; \
	dest="$(LIBDIR)/$(BUILD_ID)"; \
	mkdir -p "$(LIBDIR)" "$(BINDIR)"; \
	rm -rf "$$dest.tmp"; cp -a "$(RELEASE)" "$$dest.tmp"; mv "$$dest.tmp" "$$dest"; \
	sed -e "s|@RELEASE@|$$dest|" -e "s|@BUILD@|$(BUILD_ID)|" rel/launcher.sh.in > "$(BINDIR)/.$(BIN).tmp"; \
	chmod 755 "$(BINDIR)/.$(BIN).tmp"; \
	mv -f "$(BINDIR)/.$(BIN).tmp" "$(BINDIR)/$(BIN)"; \
	ls -1d "$(LIBDIR)"/*/ | sort | head -n -2 | while read -r old; do rm -rf "$$old"; done; \
	echo "installed $(BINDIR)/$(BIN) (release in $$dest)"
	@$(MAKE) --no-print-directory install-config install-env

install-config:
	@set -e; \
	if [ ! -e "$(CONFIG)" ]; then \
		install -Dm644 $(TEMPLATE) "$(CONFIG)"; \
		echo "installed $(CONFIG) from $(TEMPLATE)"; \
	elif [ ! -t 0 ]; then \
		echo "kept the existing $(CONFIG) (no terminal to ask; run make install from a terminal to update or replace it)"; \
	else \
		echo; \
		echo "$(B)Config$(N)  $(CONFIG) already exists."; \
		"$(BINDIR)/$(BIN)" config version "$(CONFIG)" | sed 's/^/  /'; \
		echo "  u  Update   add the settings this version is missing; nothing else changes (default)"; \
		echo "  k  Keep     leave the file untouched"; \
		echo "  r  Replace  back it up, then start over from the template (the port is kept)"; \
		while :; do \
			printf 'Choose [U/k/r]: '; \
			if ! read answer; then echo; echo "kept $(CONFIG)"; break; fi; \
			case "$$answer" in \
			""|u|U) "$(BINDIR)/$(BIN)" config update "$(CONFIG)"; break ;; \
			k|K)    echo "kept $(CONFIG)"; break ;; \
			r|R)    backup="$(CONFIG).$$(date +%Y%m%d-%H%M%S).bak"; \
			        cp -p "$(CONFIG)" "$$backup"; \
			        install -m644 $(TEMPLATE) "$(CONFIG)"; \
			        "$(BINDIR)/$(BIN)" config carry-port "$$backup" "$(CONFIG)"; \
			        echo "replaced $(CONFIG) (backup: $$backup)"; break ;; \
			*)      echo "Please answer u, k or r." ;; \
			esac; \
		done; \
	fi

install-env:
	@set -e; \
	default="$$HOME/.secrets/$(BIN).env"; \
	if [ -t 0 ]; then \
		echo; \
		echo "$(B)Secrets$(N)  Where should the env file go? (systemd passes it in with EnvironmentFile=)"; \
		printf 'Path [~/.secrets/$(BIN).env]: '; \
		read answer || answer=""; \
	else \
		answer=""; \
	fi; \
	case "$$answer" in \
	"")    envfile="$$default" ;; \
	"~")   envfile="$$HOME" ;; \
	"~/"*) envfile="$$HOME/$${answer#"~/"}" ;; \
	*)     envfile="$$answer" ;; \
	esac; \
	dir=$$(dirname "$$envfile"); \
	mkdir -p "$$dir"; \
	if [ "$$dir" = "$$HOME/.secrets" ]; then chmod 700 "$$dir"; fi; \
	if [ ! -e "$$envfile" ]; then \
		install -m600 $(ENV_EXAMPLE) "$$envfile"; \
		echo "installed $$envfile from $(ENV_EXAMPLE); fill in the secrets"; \
	elif [ ! -t 0 ]; then \
		echo "kept the existing $$envfile (no terminal to ask; run make install from a terminal to update or replace it)"; \
	else \
		status=$$("$(BINDIR)/$(BIN)" env-file status "$(CURDIR)/$(ENV_EXAMPLE)" "$$envfile"); \
		echo "  $$status"; \
		case "$$status" in \
		*"is missing"*) \
			echo "  u  Update   add the missing variables, empty; existing lines stay as they are (default)"; \
			echo "  k  Keep     leave the file untouched"; \
			echo "  r  Replace  start over from $(ENV_EXAMPLE), keeping the value of every variable still in it"; \
			while :; do \
				printf 'Choose [U/k/r]: '; \
				if ! read answer; then echo; echo "kept $$envfile"; break; fi; \
				case "$$answer" in \
				""|u|U) "$(BINDIR)/$(BIN)" env-file update "$(CURDIR)/$(ENV_EXAMPLE)" "$$envfile"; break ;; \
				k|K)    echo "kept $$envfile"; break ;; \
				r|R)    "$(BINDIR)/$(BIN)" env-file replace "$(CURDIR)/$(ENV_EXAMPLE)" "$$envfile"; break ;; \
				*)      echo "Please answer u, k or r." ;; \
				esac; \
			done ;; \
		esac; \
	fi; \
	echo "In ServiceMan, use $$envfile as the service's env file."

uninstall:
	rm -f "$(BINDIR)/$(BIN)"
	rm -rf "$(LIBDIR)"
	@echo "removed $(BINDIR)/$(BIN) and $(LIBDIR); the config in $(CONFIG_DIR) and the env file are kept"

clean:
	rm -f $(BIN)
	rm -rf _build/prod/rel

test:
	mix test

.PHONY: build install install-config install-env uninstall clean test
