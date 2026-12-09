;; -*- lexical-binding: t -*-

(straight-use-package 'pdf-tools)

;; Keep the native helper outside straight's disposable build directory.
(setq pdf-info-epdfinfo-program
      (expand-file-name "straight/repos/pdf-tools/server/epdfinfo"
                        user-emacs-directory))

;; Line numbers interfere with the image-based PDF viewer.
(add-hook 'pdf-view-mode-hook
          (lambda () (display-line-numbers-mode -1)))

;; Activate PDF Tools on demand when opening a PDF.
(pdf-loader-install)

(provide 'init-pdf)
