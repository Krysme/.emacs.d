;; -*- lexical-binding: t -*-


(add-to-list 'load-path (expand-file-name "lisp" user-emacs-directory))

;; load straight
(require 'preload)

; (require 'init-eshell)
(require 'init-company)
(require 'init-paredit)
(require 'init-evil)
(require 'init-vertico)
(require 'init-elisp)
(require 'init-git)
(require 'init-utils)
(require 'init-which-key)
(require 'init-yasnippet)
(require 'init-treemacs)
(require 'settings)
(require 'init-markdown)
(require 'init-org-mode)
(require 'init-pdf)
(require 'init-projectile)
(require 'init-nix)

(require 'init-vscode)
(require 'init-eat)
(require 'init-agent-shell)


;; languages
(require 'init-lsp)
(require 'init-racket)
(require 'init-c-cpp)
(require 'init-haskell)
(require 'init-clojure)
(require 'init-rust)
(require 'init-agda)



(setq custom-file (expand-file-name "custom.el" user-emacs-directory))

