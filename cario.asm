; MARIO.ASM - Super Mario Engine (themed as Cario, a car), one .COM program for NASM
;   Group: Nisha Abbas 25F-0775, Fatima Ahmad 25F-0721   Instructor: Mr. Shahzad Tanveer
;   build:  nasm -f bin mario.asm -o MARIO.COM        run in DOSBox with  cycles=max
; Keys: Left/Right move, Left Shift run, Space jump, P pause, Esc back/exit, Enter select
; Debug keys (also in README): T = set clock to 5 s, C = set coins to 99
; Conventions: every procedure takes its inputs on the stack (first pushed = leftmost argument,
;   callee pops them with RET n) and preserves every register it does not return (PUSH/POP of AX CX DX BX SI DI).
;   Results come back in AX (and BX for GetTile); the procedure writes them into its saved slot.
; Fixed point 8.8: velocity is a word (high byte = whole pixels).  A position is a whole-pixel
;   word plus a fraction byte stored 8 bytes later in the same record (see AddFixed).
; Record layout (hero and every enemy/shell/mushroom):
;   +0 x  +2 y  +4 w  +6 h  (hit box, pixels)  +8 xfrac  +10 yfrac  +12 vx  +14 vy  +16 type  +18 timer
; Enemy types: 0 free, 1 Goomba(cone), 2 Koopa(tyre), 3 idle shell, 4 sliding shell, 5 mushroom(fuel can), 6 flat Goomba
        org 100h

; ---------------------------------------------------------------- constants
COL_BLACK       equ 0
COL_WHITE       equ 4
COL_PINK        equ 7
COL_GOLD        equ 11
COL_RED         equ 13
COL_TEAL        equ 15
COL_SKY         equ 21
S_TITLE         equ 0
S_PLAY          equ 1
S_PAUSE         equ 2
S_DYING         equ 3
S_LIFE          equ 4
S_WIN           equ 5
S_DONE          equ 6
S_OVER          equ 7
S_EXIT          equ 8
K_ESC           equ 01h
K_T             equ 14h
K_P             equ 19h
K_ENTER         equ 1Ch
K_C             equ 2Eh
K_SHIFT         equ 2Ah
K_SPACE         equ 39h
K_UP            equ 48h
K_LEFT          equ 4Bh
K_RIGHT         equ 4Dh
K_DOWN          equ 50h
ACCEL           equ 0040h    ; 2x manual (0020h)
FRICTION        equ 0020h    ; 2x manual (0010h)
WALK_MAX        equ 0300h    ; 2x manual (0180h)
RUN_MAX         equ 0500h    ; 2x manual (0280h)
GRAVITY         equ 0100h    ; 4x manual: gravity scales with the square of the speed factor
MAX_FALL        equ 0800h    ; 2x manual (0400h)
JUMP_V          equ 0F480h   ; -11.5 px/frame: jump still about 3.8 tiles with the stronger gravity
JUMP_CUT        equ 0FC00h   ; 2x manual (FE00h)
BOUNCE          equ 0FA00h   ; 2x manual (FD00h)
BOUNCE_HI       equ 0F800h   ; 2x manual (FC00h)
SHELL_V         equ 0600h    ; 2x manual (0300h)
SHELL_BACK      equ 0FA00h   ; -SHELL_V
DIE_HOP         equ 0F634h   ; death hop still about 48 px
INVULN_FRAMES   equ 60
SOLID_MASK      equ 00FEh               ; tile codes 1..7 are solid (one bit per code)
MAX_CAM         equ 3520                ; level width 3840 - 320
TIMER_DIV       equ 39772               ; 1193182 / 39772 = 30 ticks per second

; ---------------------------------------------------------------- start-up
; ----------------------------------------------------------------------
; Procedure: start
; Purpose:  Program entry. Sets VGA mode 13h, reserves the frame buffer segment (CS+1000h), decodes
;           sprites and level, loads the palette, hooks INT 08h (30 Hz) and INT 09h, runs the game
;           loop (wait for a tick, run the state procedure, Flip), and on exit restores the timer
;           rate, both vectors and text mode before returning to DOS.
; Inputs:   none
; Outputs:  none (ends with INT 21h AH=4Ch)
; Changes:  all registers (program entry point)
start:  cld
        mov ax,13h                      ; VGA mode 13h
        int 10h
        mov ax,cs                       ; frame buffer = the 64 KB segment after ours
        add ax,1000h
        mov [bufseg],ax
        call BuildXlat
        call DecodeSprites
        call DecodeLevel
        call LoadPalette
        mov ax,3508h                    ; save and replace the timer vector
        int 21h
        mov [old_int8],bx
        mov [old_int8+2],es
        mov dx,Int8Handler
        mov ax,2508h
        int 21h
        mov ax,3509h                    ; save and replace the keyboard vector
        int 21h
        mov [old_int9],bx
        mov [old_int9+2],es
        mov dx,Int9Handler
        mov ax,2509h
        int 21h
        push cs
        pop es
        mov al,36h                      ; timer channel 0 to 30 Hz
        out 43h,al
        mov ax,TIMER_DIV
        out 40h,al
        mov al,ah
        out 40h,al
mainloop:
        mov ax,[ticks]                  ; wait for the next timer tick
.wait:  cmp ax,[ticks]
        je .wait
        mov bx,[state]                  ; jump table indexed by the state number
        shl bx,1
        call word [state_table+bx]
        call Flip
        cmp word [state],S_EXIT
        jne mainloop
        mov al,36h                      ; the one exit path: timer rate back to 18.2 Hz
        out 43h,al
        xor al,al
        out 40h,al
        out 40h,al
        push ds
        lds dx,[old_int8]
        mov ax,2508h
        int 21h
        pop ds
        push ds
        lds dx,[old_int9]
        mov ax,2509h
        int 21h
        pop ds
        mov ax,3                        ; text mode
        int 10h
        mov ax,4C00h                    ; back to DOS
        int 21h

; ---------------------------------------------------------------- interrupt handlers
; ----------------------------------------------------------------------
; Procedure: Int8Handler
; Purpose:  Timer interrupt (INT 08h): count one tick for the game loop, then chain to the original
;           BIOS handler.
; Inputs:   none (hardware interrupt, 30 per second)
; Outputs:  [ticks] + 1
; Changes:  none (the original handler ends with IRET)
Int8Handler:
        inc word [cs:ticks]
        jmp far [cs:old_int8]

; ----------------------------------------------------------------------
; Procedure: Int9Handler
; Purpose:  Keyboard interrupt (INT 09h): read the scan code from port 60h and keep keytab[scan
;           code] = 1 while the key is held, 0 when released. The E0h prefix is ignored. Sends the
;           end-of-interrupt signal.
; Inputs:   scan code from port 60h
; Outputs:  keytab (128-byte key-state table)
; Changes:  none (AX and BX are saved; IRET restores the flags)
Int9Handler:
        push ax
        push bx
        in al,60h
        cmp al,0E0h
        je .eoi
        mov bl,al
        and bl,7Fh
        xor bh,bh
        mov ah,1
        test al,80h
        jz .store
        xor ah,ah
.store: mov [cs:keytab+bx],ah
.eoi:   mov al,20h
        out 20h,al
        pop bx
        pop ax
        iret

; ---------------------------------------------------------------- game states (jump table entries)
; ----------------------------------------------------------------------
; Procedure: s_title
; Purpose:  TITLE state: draws the live level start with the menu panel. Up/Down move the highlight,
;           Enter on START begins a new game, Enter on EXIT or Esc leaves the program.
; Inputs:   keytab (Up, Down, Enter, Esc), [menu]
; Outputs:  [menu], [state] (PLAY or EXIT), new game data
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_title:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        call ResetLevel
        call DrawScene
        push 40
        push 32
        push 240
        push 112
        push COL_GOLD
        call Panel
        push title_texts
        call DrawTexts
        mov ax,84
        cmp word [menu],0
        je .arrow
        mov ax,100
.arrow: push 104
        push ax
        push '>'
        push COL_GOLD
        call DrawChar
        cmp byte [keytab+K_UP],0
        je .down
        mov word [menu],0
.down:  cmp byte [keytab+K_DOWN],0
        je .esc
        mov word [menu],1
.esc:   cmp byte [keytab+K_ESC],0
        jne .quit
        cmp byte [keytab+K_ENTER],0
        je .done
        mov byte [keytab+K_ENTER],0
        cmp word [menu],0
        jne .quit
        call NewGame
        mov word [state],S_PLAY
        jmp .done
.quit:  mov word [state],S_EXIT
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_play
; Purpose:  PLAYING state: one frame in the order of manual section 5.13: P and Esc, debug keys,
;           UpdateHero, UpdateEnts, ResolveHero, TouchTiles, Clock, pit check, Camera, DrawWorld. It
;           stops early when Mario dies or touches the flag.
; Inputs:   keytab and all game data
; Outputs:  [state] may change (PAUSE, TITLE, DYING, WIN)
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_play:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        cmp byte [keytab+K_P],0
        je .esc
        mov byte [keytab+K_P],0
        mov word [state],S_PAUSE
        jmp .done
.esc:   cmp byte [keytab+K_ESC],0
        je .frame
        mov byte [keytab+K_ESC],0
        mov word [state],S_TITLE
        jmp .done
.frame: cmp byte [keytab+K_T],0         ; debug keys
        je .debug_c
        mov word [time],5
.debug_c:
        cmp byte [keytab+K_C],0
        je .step
        mov word [coins],99
.step:  mov ax,[hero_y]
        add ax,[hero_h]
        mov [prevfeet],ax               ; feet position before this frame's move
        call UpdateHero
        call UpdateEnts
        call ResolveHero
        cmp word [state],S_PLAY         ; hurt to death this frame: skip the rest of the logic
        jne .camera
        call TouchTiles
        cmp word [state],S_PLAY         ; flag touched: the clock is frozen from now on
        jne .camera
        call Clock
        cmp word [hero_y],192           ; pit
        jl .camera
        push 1
        call Die
.camera: call Camera
        call DrawWorld
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_pause
; Purpose:  PAUSED state: draws the frozen world and the PAUSED panel. P resumes (the clock restarts
;           from now), Esc returns to the title.
; Inputs:   keytab (P, Esc)
; Outputs:  [state] (PLAY or TITLE), [lastsec]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_pause:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        call DrawWorld
        push 80
        push 76
        push 160
        push 48
        push COL_GOLD
        call Panel
        push pause_texts
        call DrawTexts
        cmp byte [keytab+K_P],0
        je .esc
        mov byte [keytab+K_P],0
        mov ax,[ticks]                  ; the clock restarts from now
        mov [lastsec],ax
        mov word [state],S_PLAY
.esc:   cmp byte [keytab+K_ESC],0
        je .done
        mov byte [keytab+K_ESC],0
        mov word [state],S_TITLE
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_dying
; Purpose:  DYING state: Mario hops (not for pits) and falls off the screen with gravity and no
;           collisions. After 45 frames lives-1, then LIFE LOST or GAME OVER.
; Inputs:   [dtm], [lives], hero data
; Outputs:  [state] (LIFE or OVER), [lives], [dtm]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_dying:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        add word [hero_vy],GRAVITY
        push hero_y
        push word [hero_vy]
        call AddFixed
        call DrawWorld
        dec word [dtm]
        jnz .done
        dec word [lives]
        mov word [dtm],60
        mov word [state],S_LIFE
        cmp word [lives],0
        jne .done
        mov word [state],S_OVER
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_life
; Purpose:  LIFE LOST state: black screen with WORLD 1-1, the car icon and the lives left for 60
;           frames (2 s), then ResetLevel and PLAYING.
; Inputs:   [dtm], [lives]
; Outputs:  [state] (PLAY), level reset when the time is over
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_life:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push COL_BLACK
        call ClearBuf
        push 48
        push 32
        push 224
        push 136
        push COL_TEAL
        call Panel
        push life_texts
        call DrawTexts
        push 112
        push 88
        push spr_car_stand
        push 0
        call DrawSprite
        push 152
        push 96
        push word [lives]
        push 0
        push 2
        call DrawNum
        dec word [dtm]
        jnz .done
        call ResetLevel
        mov word [state],S_PLAY
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_win
; Purpose:  WIN SEQUENCE state: Mario slides down the pole, disappears for about 1 s, then the time
;           bonus (time x 50) is added to the score and LEVEL COMPLETE starts.
; Inputs:   hero data, [time], [dtm]
; Outputs:  [state] (DONE), [bonus], [score]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_win:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov ax,[hero_y]
        add ax,[hero_h]
        cmp ax,144
        jge .walk
        add word [hero_y],4
        jmp .draw
.walk:  cmp word [dtm],0
        jne .count
        mov word [dtm],30
        mov word [hero_y],300           ; Mario "disappears" into the castle
.count: dec word [dtm]
        jnz .draw
        mov ax,[time]
        mov cx,50
        mul cx
        mov [bonus],ax
        push ax
        call AddScore
        mov word [state],S_DONE
.draw:  call DrawWorld
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_end
; Purpose:  LEVEL COMPLETE and GAME OVER state (same layout): final score, coins, time and the time
;           bonus. Enter returns to the title.
; Inputs:   [state] (DONE or OVER), score data, keytab (Enter)
; Outputs:  [state] (TITLE)
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_end:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push COL_BLACK
        call ClearBuf
        mov si,str_over
        mov bx,COL_RED
        cmp word [state],S_DONE
        jne .draw
        mov si,str_done
        mov bx,COL_GOLD
.draw:  push 24
        push 16
        push 272
        push 160
        push bx
        call Panel
        push 96
        push 36
        push si
        push bx
        call DrawText
        push end_texts
        call DrawTexts
        push 176
        push 76
        push word [score]
        push word [score+2]
        push 6
        call DrawNum
        push 176
        push 96
        push word [coins]
        push 0
        push 2
        call DrawNum
        push 176
        push 116
        push word [time]
        push 0
        push 3
        call DrawNum
        cmp word [bonus],0
        je .enter
        push 64
        push 136
        push str_bonus
        push COL_WHITE
        call DrawText
        push 176
        push 136
        push word [bonus]
        push 0
        push 5
        call DrawNum
.enter: cmp byte [keytab+K_ENTER],0
        je .done
        mov byte [keytab+K_ENTER],0
        mov word [state],S_TITLE
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ---------------------------------------------------------------- game setup
; ----------------------------------------------------------------------
; Procedure: NewGame
; Purpose:  Start a new game: score 0, coins 0, lives 3, then a fresh level.
; Inputs:   none
; Outputs:  none
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
NewGame:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        xor ax,ax
        mov [score],ax
        mov [score+2],ax
        mov [coins],ax
        mov word [lives],3
        call ResetLevel
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: ResetLevel
; Purpose:  Original map -> working map (REP MOVSW), enemy start table, hero start values, clock and
;           camera. Used for every new life and every new game.
; Inputs:   none
; Outputs:  working map, enemy table, hero data, [cam], [bonus], [lastsec]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
ResetLevel:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push es
        push ds
        pop es
        cld
        mov si,lvl
        mov di,map
        mov cx,1440
        rep movsw
        mov si,enemy_start
        mov di,ents
        mov cx,80
        rep movsw
        mov si,hero_tpl
        mov di,hero_x
        mov cx,14
        rep movsw
        mov ax,[ticks]
        mov [lastsec],ax
        mov word [cam],0
        mov word [bonus],0
        pop es
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ---------------------------------------------------------------- tiles
; ----------------------------------------------------------------------
; Procedure: GetTile
; Purpose:  Tile code at a world PIXEL position. Outside the map: left/right = solid wall,
;           above/below = sky.
; Inputs:   px, py (pushed in this order, world pixels)
; Outputs:  AX = tile code, BX = address of that tile in the working map
; Changes:  AX and BX (results); the others are saved with PUSH/POP
GetTile:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov ax,[bp+6]
        mov bx,[bp+4]
        mov si,dummy_wall
        cmp ax,3840
        jae .read
        mov si,dummy_sky
        cmp bx,192
        jae .read
        mov cl,4                        ; pixel -> tile
        shr ax,cl
        shr bx,cl
        mov dx,bx
        mov cl,8                        ; row * 240 = row*256 - row*16
        shl bx,cl
        mov cl,4
        shl dx,cl
        sub bx,dx
        add bx,ax
        add bx,map
        mov si,bx
.read:  mov al,[si]
        xor ah,ah
        mov [bp-2],ax
        mov [bp-8],si
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 4

; ----------------------------------------------------------------------
; Procedure: Scan
; Purpose:  Look at the tiles along a line of len pixels starting at (x,y), going down when
;           vertical<>0 and right otherwise, with probes at most 15 pixels apart.
; Inputs:   x, y, len, vertical (pushed in this order)
; Outputs:  AX = bit mask, bit n set when tile code n was seen
; Changes:  AX (result); the others are saved with PUSH/POP
Scan:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        xor di,di
        mov si,[bp+6]
        dec si                          ; offset of the last pixel
.probe: mov ax,[bp+10]
        mov bx,[bp+8]
        cmp word [bp+4],0
        je .across
        add bx,si
        jmp .look
.across: add ax,si
.look:  push ax
        push bx
        call GetTile
        mov cx,ax
        mov ax,1
        shl ax,cl
        or di,ax
        test si,si
        jz .end
        sub si,15                       ; probes at most 15 pixels apart: no tile row is missed
        jns .probe
        xor si,si
        jmp .probe
.end:   mov [bp-2],di
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 8

; ----------------------------------------------------------------------
; Procedure: Hit
; Purpose:  Mario's head hit the block at this pixel: brick (Super Mario breaks it, +50), coin block
;           (becomes empty, +200 and coins+1) or mushroom block (becomes empty and a mushroom
;           appears on top).
; Inputs:   px, py (pushed in this order)
; Outputs:  working map changed; score, coins or enemy table changed
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
Hit:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push word [bp+6]
        push word [bp+4]
        call GetTile
        cmp ax,2
        je .brick
        cmp ax,3
        je .coin_block
        cmp ax,4
        jne .done
        mov byte [bx],5                 ; mushroom block becomes empty
        mov si,ents
        mov cx,8
.find:  cmp word [si+16],0
        je .spawn
        add si,20
        dec cx
        jnz .find
        jmp .done
.spawn: mov di,si
        mov si,mush_tpl
        push es
        push ds
        pop es
        cld
        mov cx,10
        rep movsw
        pop es
        sub di,20
        mov ax,[bp+6]
        and ax,0FFF0h
        mov [di],ax
        mov ax,[bp+4]
        and ax,0FFF0h
        sub ax,16
        mov [di+2],ax
        jmp .done
.brick: cmp word [hero_hp],2            ; only Super Mario breaks bricks
        jne .done
        mov byte [bx],0
        push 50
        call AddScore
        jmp .done
.coin_block:
        mov byte [bx],5
        call AddCoin
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 4

; ----------------------------------------------------------------------
; Procedure: TouchPoint
; Purpose:  One pixel position of Mario: a coin tile is collected, a flag pole tile starts the win
;           sequence and scores by the map row of Mario's feet.
; Inputs:   px, py (pushed in this order)
; Outputs:  map, score, coins, [state] (WIN)
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
TouchPoint:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        cmp word [state],S_PLAY
        jne .done
        push word [bp+6]
        push word [bp+4]
        call GetTile
        cmp ax,8
        jne .pole
        mov byte [bx],0
        call AddCoin
        jmp .done
.pole:  cmp ax,9
        jne .done
        mov ax,[hero_y]                 ; points by the map row of Mario's feet
        add ax,[hero_h]
        dec ax
        mov cl,4
        shr ax,cl
        cmp ax,9
        jbe .row
        mov ax,9
.row:   shl ax,1
        mov bx,ax
        push word [flag_points+bx]
        call AddScore
        mov ax,[bp+6]                   ; snap to the pole
        and ax,0FFF0h
        add ax,2
        mov [hero_x],ax
        mov word [hero_vx],0
        mov word [hero_vy],0
        mov word [on_ground],1
        mov word [dtm],0
        mov word [state],S_WIN
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 4

; ----------------------------------------------------------------------
; Procedure: TouchColumn
; Purpose:  Look at Mario's head, middle and feet along one pixel column with TouchPoint.
; Inputs:   px (one word on the stack)
; Outputs:  map, score, coins, [state]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
TouchColumn:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov bx,[bp+4]                   ; BX = pixel column to look at
        push bx                         ; head
        push word [hero_y]
        call TouchPoint
        mov ax,[hero_h]                 ; middle
        shr ax,1
        add ax,[hero_y]
        push bx
        push ax
        call TouchPoint
        mov ax,[hero_y]                 ; feet (last pixel row of the hit box)
        add ax,[hero_h]
        dec ax
        push bx
        push ax
        call TouchPoint
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 2

; ----------------------------------------------------------------------
; Procedure: TouchTiles
; Purpose:  Coins and flag pole against the whole hit box: left edge, centre and right edge columns.
; Inputs:   none
; Outputs:  map, score, coins, [state]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
TouchTiles:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov bx,[hero_x]                 ; left edge of the hit box
        push bx
        call TouchColumn
        mov bx,[hero_x]                 ; centre
        add bx,6
        push bx
        call TouchColumn
        mov bx,[hero_x]                 ; right edge = x + width - 1
        add bx,[hero_w]
        dec bx
        push bx
        call TouchColumn
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ---------------------------------------------------------------- score and lives
; ----------------------------------------------------------------------
; Procedure: AddScore
; Purpose:  Add points to the 32-bit score with ADD/ADC and clamp it at 999,999.
; Inputs:   points (one word on the stack)
; Outputs:  [score], [score+2]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
AddScore:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov ax,[bp+4]
        add [score],ax
        adc word [score+2],0
        cmp word [score+2],0Fh
        jb .done
        ja .clamp
        cmp word [score],423Fh
        jbe .done
.clamp: mov word [score+2],0Fh
        mov word [score],423Fh
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 2

; ----------------------------------------------------------------------
; Procedure: AddLife
; Purpose:  One more life, never above 99.
; Inputs:   none
; Outputs:  [lives]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
AddLife:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        cmp word [lives],99
        jae .done
        inc word [lives]
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: AddCoin
; Purpose:  Coins + 1 and +200 points. At 100 coins the counter returns to 0 and a life is added.
; Inputs:   none
; Outputs:  [coins], [score], [lives]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
AddCoin:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        inc word [coins]
        push 200
        call AddScore
        cmp word [coins],100
        jb .done
        mov word [coins],0
        call AddLife
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: Die
; Purpose:  Start the death sequence: state DYING for 45 frames; Mario hops up first unless pit<>0.
;           Ignored when the state is not PLAYING.
; Inputs:   pit (one word: 0 = normal death, 1 = pit)
; Outputs:  [state], [dtm], hero speeds
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
Die:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        cmp word [state],S_PLAY
        jne .done
        mov word [state],S_DYING
        mov word [dtm],45
        mov word [on_ground],0
        mov word [hero_vx],0
        mov word [hero_vy],0
        cmp word [bp+4],0
        jne .done
        mov word [hero_vy],DIE_HOP
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 2

; ---------------------------------------------------------------- physics
; ----------------------------------------------------------------------
; Procedure: AddFixed
; Purpose:  Add a signed 8.8 velocity to a position: whole pixels to the word at [ptr], fraction to
;           the byte at [ptr+8].
; Inputs:   ptr, vel (pushed in this order)
; Outputs:  the position word and its fraction byte
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
AddFixed:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov bx,[bp+6]
        mov ax,[bp+4]
        mov dl,ah                       ; whole pixels, sign-extended into DX
        xor dh,dh
        test dl,80h
        jz .add
        mov dh,0FFh
.add:   add [bx+8],al
        adc [bx],dx
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 4

; ----------------------------------------------------------------------
; Procedure: MoveBody
; Purpose:  Move a record by its velocity, horizontal first then vertical, with tile collision. A
;           wall hit clears vx, landing or a head hit clears vy.
; Inputs:   rec (address of the record)
; Outputs:  AX: bit0 = hit a wall, bit1 = landed, bit2 = head hit a tile
; Changes:  AX (result); the others are saved with PUSH/POP
MoveBody:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov bx,[bp+4]
        xor dx,dx
        push bx                         ; ---- horizontal
        push word [bx+12]
        call AddFixed
        mov ax,[bx+12]
        test ax,ax
        jz .vertical
        js .going_left
        mov ax,[bx]                     ; moving right: look at the right edge pixel
        add ax,[bx+4]
        dec ax
        push ax
        push word [bx+2]
        push word [bx+6]
        push 1
        call Scan
        test ax,SOLID_MASK
        jz .vertical
        mov ax,[bx]
        add ax,[bx+4]
        dec ax
        and ax,0FFF0h
        sub ax,[bx+4]
        mov [bx],ax
        jmp .stop_x
.going_left:
        push word [bx]
        push word [bx+2]
        push word [bx+6]
        push 1
        call Scan
        test ax,SOLID_MASK
        jz .vertical
        mov ax,[bx]
        and ax,0FFF0h
        add ax,16
        mov [bx],ax
.stop_x: mov word [bx+8],0
        mov word [bx+12],0
        or dx,1
.vertical:                              ; ---- vertical
        mov ax,bx
        add ax,2
        push ax
        push word [bx+14]
        call AddFixed
        mov ax,[bx+14]
        test ax,ax
        js .going_up
        push word [bx]                  ; falling or resting: tiles just below the feet
        mov ax,[bx+2]
        add ax,[bx+6]
        push ax
        push word [bx+4]
        push 0
        call Scan
        test ax,SOLID_MASK
        jz .finished
        mov ax,[bx+2]
        add ax,[bx+6]
        and ax,0FFF0h
        sub ax,[bx+6]
        mov [bx+2],ax
        mov word [bx+10],0
        mov word [bx+14],0
        or dx,2
        jmp .finished
.going_up:
        push word [bx]
        push word [bx+2]
        push word [bx+4]
        push 0
        call Scan
        test ax,SOLID_MASK
        jz .finished
        mov ax,[bx+2]
        and ax,0FFF0h
        add ax,16
        mov [bx+2],ax
        mov word [bx+10],0
        mov word [bx+14],0
        or dx,4
.finished:
        mov [bp-2],dx
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 2

; ----------------------------------------------------------------------
; Procedure: Overlap
; Purpose:  Rectangle overlap test of two records (x, y, w, h).
; Inputs:   recA, recB (addresses, pushed in this order)
; Outputs:  AX = 1 when they overlap, 0 otherwise
; Changes:  AX (result); the others are saved with PUSH/POP
Overlap:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov si,[bp+6]
        mov di,[bp+4]
        xor dx,dx
        mov ax,[di]
        add ax,[di+4]
        cmp [si],ax
        jge .out
        mov ax,[si]
        add ax,[si+4]
        cmp [di],ax
        jge .out
        mov ax,[di+2]
        add ax,[di+6]
        cmp [si+2],ax
        jge .out
        mov ax,[si+2]
        add ax,[si+6]
        cmp [di+2],ax
        jge .out
        mov dx,1
.out:   mov [bp-2],dx
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 4

; ----------------------------------------------------------------------
; Procedure: UpdateHero
; Purpose:  Keys -> horizontal speed (accelerate, brake, friction), jump rules (ground only, cut
;           when Space is released), gravity, then MoveBody and head hits.
; Inputs:   keytab, hero data
; Outputs:  hero data, [on_ground], [chain]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
UpdateHero:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov dx,WALK_MAX
        cmp byte [keytab+K_SHIFT],0
        je .keys
        mov dx,RUN_MAX
.keys:  xor bx,bx                       ; BX = target speed, CX = how fast we get there
        mov cx,FRICTION
        cmp byte [keytab+K_RIGHT],0
        je .left
        add bx,dx
        mov cx,ACCEL
        mov word [face],0
.left:  cmp byte [keytab+K_LEFT],0
        je .speed
        sub bx,dx
        mov cx,ACCEL
        mov word [face],1
.speed: mov ax,[hero_vx]
        cmp ax,bx
        je .store
        jl .faster
        sub ax,cx
        cmp ax,bx
        jge .store
        mov ax,bx
        jmp .store
.faster: add ax,cx
        cmp ax,bx
        jle .store
        mov ax,bx
.store: mov [hero_vx],ax
        cmp word [on_ground],0
        je .airborne
        cmp byte [keytab+K_SPACE],0     ; jump only from the ground
        je .gravity
        mov word [hero_vy],JUMP_V
        mov word [on_ground],0
        jmp .gravity
.airborne:
        cmp byte [keytab+K_SPACE],0     ; Space released while rising: cut the jump short
        jne .gravity
        cmp word [hero_vy],JUMP_CUT
        jge .gravity
        mov word [hero_vy],JUMP_CUT
.gravity:
        add word [hero_vy],GRAVITY
        cmp word [hero_vy],MAX_FALL
        jle .move
        mov word [hero_vy],MAX_FALL
.move:  push hero_x
        call MoveBody
        mov word [on_ground],0
        test ax,2
        jz .head
        mov word [on_ground],1
        mov word [chain],0
.head:  test ax,4
        jz .done
        mov ax,[hero_x]
        add ax,6
        push ax
        mov ax,[hero_y]
        dec ax
        push ax
        call Hit
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: Camera
; Purpose:  Follow Mario past screen x 160, never move back, stop at the level end (3520), and keep
;           Mario right of the left screen edge.
; Inputs:   [hero_x], [cam]
; Outputs:  [cam], [hero_x], [hero_vx]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
Camera:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov ax,[hero_x]
        sub ax,2                        ; sprite world x
        sub ax,160
        cmp ax,MAX_CAM
        jle .never_back
        mov ax,MAX_CAM
.never_back:
        cmp ax,[cam]
        jle .wall
        mov [cam],ax
.wall:  mov ax,[cam]
        add ax,2
        cmp [hero_x],ax
        jge .done
        mov [hero_x],ax
        mov word [hero_vx],0
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: Clock
; Purpose:  Invulnerability timer (every frame) and game clock (one unit per 30 ticks). The clock
;           reaching 0 starts the death sequence.
; Inputs:   [ticks], [lastsec]
; Outputs:  [inv], [time], [lastsec]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
Clock:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        cmp word [inv],0
        je .second
        dec word [inv]
.second: mov ax,[ticks]
        sub ax,[lastsec]
        cmp ax,30
        jb .done
        add word [lastsec],30
        dec word [time]
        jnz .done
        push 0
        call Die
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ---------------------------------------------------------------- enemies
; ----------------------------------------------------------------------
; Procedure: UpdateEnts
; Purpose:  Run EnemyStep for each of the 8 records of the enemy table.
; Inputs:   none
; Outputs:  enemy table
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
UpdateEnts:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov si,ents
        mov cx,8
.each:  push si
        call EnemyStep
        add si,20
        dec cx
        jnz .each
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: EnemyStep
; Purpose:  One enemy, shell or mushroom: activation, flat timer, gravity, movement, turning, shell
;           kills. A wall reverses the speed the record had before MoveBody cleared it; two walkers
;           that overlap each walk away from each other (decided by x position, so they never flip
;           twice).
; Inputs:   rec (address of the record)
; Outputs:  record updated; score when a shell kills
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
EnemyStep:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov bx,[bp+4]
        cmp word [bx+16],0
        jne .active
        jmp .done
.active:
        mov ax,[bx]
        sub ax,[cam]
        cmp ax,-32                      ; more than 32 pixels left of the screen: removed
        jl .remove
        cmp ax,336                      ; further than one tile right of the screen: stands still
        jle .on_screen
        jmp .done
.on_screen:
        cmp word [bx+16],6
        jne .live
        dec word [bx+18]                ; flat Goomba disappears after its timer
        jz .flat_expired
        jmp .done
.flat_expired:
.remove: mov word [bx+16],0
        jmp .done
.live:  cmp word [bx+18],0
        je .gravity
        dec word [bx+18]
.gravity:
        add word [bx+14],GRAVITY
        cmp word [bx+14],MAX_FALL
        jle .move
        mov word [bx+14],MAX_FALL
.move:  mov di,[bx+12]                  ; speed before the move (MoveBody clears it on a wall hit)
        push bx
        call MoveBody
        mov dx,ax
        test dl,1                       ; wall: walk the other way at the same speed
        jz .edge
        not di
        inc di
        mov [bx+12],di
.edge:  cmp word [bx+16],2              ; Koopa also turns at platform edges
        jne .fell
        test dl,2
        jz .fell
        mov ax,[bx]
        cmp word [bx+12],0
        jl .lead_left
        add ax,[bx+4]
        jmp .check
.lead_left:
        dec ax
.check: push ax
        mov ax,[bx+2]
        add ax,[bx+6]
        push ax
        push 1
        push 0
        call Scan
        test ax,SOLID_MASK
        jnz .fell
        not word [bx+12]
        inc word [bx+12]
.fell:  cmp word [bx+2],192
        jb .alive
        jmp .remove
.alive:
        mov ax,[bx+16]
        cmp ax,1
        je .pairs
        cmp ax,2
        je .pairs
        cmp ax,4
        jne .done
.pairs: mov si,ents
        mov cx,8
.scan:  cmp si,bx
        je .skip
        mov ax,[si+16]
        cmp ax,1
        je .test
        cmp ax,2
        jne .skip
.test:  push bx
        push si
        call Overlap
        test ax,ax
        jz .skip
        cmp word [bx+16],4              ; sliding shell: kills it (+500)
        jne .bounce
        mov word [si+16],0
        push 500
        call AddScore
        jmp .skip
.bounce: mov ax,[bx+12]                 ; two walkers touch: each walks AWAY from the other,
        test ax,ax                      ;   so both turn once and then separate
        jns .magnitude
        not ax
        inc ax
.magnitude:                             ; AX = my speed without its sign
        mov dx,[bx]
        cmp dx,[si]
        jg .heading                     ; I am right of the other one: walk right
        not ax
        inc ax                          ; I am left of it: walk left
.heading: mov [bx+12],ax
.skip:  add si,20
        dec cx
        jnz .scan
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 2

; ----------------------------------------------------------------------
; Procedure: ResolveHero
; Purpose:  Mario against enemies, shells and mushrooms (manual 5.6): stomp and chain points, hurt
;           or death, kick, mushroom.
; Inputs:   none (reads the hero record and the enemy table)
; Outputs:  score, lives, hero data, enemy table, [state]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
ResolveHero:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov si,ents
        mov cx,8
.each:  mov ax,[si+16]
        test ax,ax
        jnz .slot_used
        jmp .next
.slot_used:
        cmp ax,6
        jne .not_flat
        jmp .next
.not_flat:
        push hero_x
        push si
        call Overlap
        test ax,ax
        jnz .touching
        jmp .next
.touching:
        mov ax,[si+16]
        cmp ax,5
        jne .not_mushroom
        jmp .mushroom
.not_mushroom:
        cmp ax,3
        jne .not_idle_shell
        jmp .kick
.not_idle_shell:
        cmp ax,4                        ; a shell just kicked ignores Mario for 8 frames
        jne .fight
        cmp word [si+18],0
        je .grace_over
        jmp .next
.grace_over:
.fight: cmp word [hero_vy],0            ; stomp: moving down, feet were above the upper half
        jle .hurt
        mov ax,[si+2]
        add ax,8
        cmp [prevfeet],ax
        jg .hurt
        mov bx,[chain]
        cmp bx,10
        jb .points
        call AddLife                    ; 11th stomp and later: 1-UP
        jmp .chained
.points: shl bx,1
        push word [chain_points+bx]
        call AddScore
.chained: inc word [chain]
        mov word [hero_vy],BOUNCE
        cmp byte [keytab+K_SPACE],0
        je .bounced
        mov word [hero_vy],BOUNCE_HI
.bounced: mov word [on_ground],0
        mov word [si+12],0
        cmp word [si+16],1
        jne .to_shell
        mov word [si+16],6              ; Goomba -> flat for 1 s
        mov word [si+18],30
        jmp .next
.to_shell: mov word [si+16],3           ; Koopa or sliding shell -> idle shell
        mov word [si+18],0
        jmp .next
.hurt:  cmp word [inv],0
        je .vulnerable
        jmp .next
.vulnerable:
        cmp word [hero_hp],2
        jne .dies
        mov word [hero_hp],1            ; Super -> Small, feet stay where they are
        add word [hero_y],16
        mov word [hero_h],16
        mov word [inv],INVULN_FRAMES
        jmp .next
.dies:  push 0
        call Die
        jmp .next
.kick:  push 400
        call AddScore
        mov word [si+16],4
        mov word [si+18],8
        mov word [si+12],SHELL_V
        mov ax,[si]
        cmp ax,[hero_x]
        jg .next
        mov word [si+12],SHELL_BACK
        jmp .next
.mushroom:
        mov word [si+16],0
        push 1000
        call AddScore
        cmp word [hero_hp],2
        je .next
        mov word [hero_hp],2            ; Small -> Super, feet stay where they are
        sub word [hero_y],16
        mov word [hero_h],32
.next:  add si,20
        dec cx
        jz .done
        jmp .each
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ---------------------------------------------------------------- drawing (all into the frame buffer)
; ----------------------------------------------------------------------
; Procedure: ClearBuf
; Purpose:  Fill the whole 320x200 frame buffer with one colour using REP STOSW.
; Inputs:   colour (one word)
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
ClearBuf:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push es
        mov es,[bufseg]
        xor di,di
        mov al,[bp+4]
        mov ah,al
        mov cx,32000
        cld
        rep stosw
        pop es
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 2

; ----------------------------------------------------------------------
; Procedure: PutPixel
; Purpose:  One pixel at offset y*320+x = y*256+y*64+x in the frame buffer; points off the screen
;           are ignored.
; Inputs:   x, y, colour (pushed in this order)
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
PutPixel:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push es
        mov ax,[bp+8]
        cmp ax,320
        jae .done
        mov bx,[bp+6]
        cmp bx,200
        jae .done
        mov es,[bufseg]
        mov di,bx
        mov cl,8
        shl bx,cl
        mov cl,6
        shl di,cl
        add di,bx
        add di,ax
        mov al,[bp+4]
        mov [es:di],al
.done:  pop es
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 6

; ----------------------------------------------------------------------
; Procedure: FillRect
; Purpose:  Filled rectangle in the frame buffer, one REP STOSB per row. The caller keeps it on the
;           screen.
; Inputs:   x, y, w, h, colour (pushed in this order)
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
FillRect:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push es
        mov es,[bufseg]
        mov bx,[bp+10]
        mov di,bx
        mov cl,8
        shl bx,cl
        mov cl,6
        shl di,cl
        add di,bx
        add di,[bp+12]
        mov al,[bp+4]
        mov dx,[bp+6]
        test dx,dx
        jz .done
        cld
.row:   mov cx,[bp+8]
        push di
        rep stosb
        pop di
        add di,320
        dec dx
        jnz .row
.done:  pop es
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 10

; ----------------------------------------------------------------------
; Procedure: Panel
; Purpose:  Black box with a 2-pixel border of the given colour.
; Inputs:   x, y, w, h, border colour (pushed in this order)
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
Panel:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push word [bp+12]
        push word [bp+10]
        push word [bp+8]
        push word [bp+6]
        push word [bp+4]
        call FillRect
        mov ax,[bp+12]
        add ax,2
        push ax
        mov ax,[bp+10]
        add ax,2
        push ax
        mov ax,[bp+8]
        sub ax,4
        push ax
        mov ax,[bp+6]
        sub ax,4
        push ax
        push COL_BLACK
        call FillRect
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 10

; ----------------------------------------------------------------------
; Procedure: DrawSprite
; Purpose:  16 wide, 16 high (32 with flags bit1) sprite, colour 0 transparent. flags: bit0 =
;           mirror, bit1 = tall, bit2 = blink (skipped on odd ticks). Clipped on all four screen
;           edges; x and y are signed.
; Inputs:   x, y, addr, flags (pushed in this order)
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawSprite:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push es
        mov es,[bufseg]
        mov ax,[bp+4]
        test al,4
        jz .shown
        test byte [ticks],1
        jz .blink_on
        jmp .done
.blink_on:
.shown: mov dx,16                       ; DX = sprite height
        test al,2
        jz .clip_x
        mov dx,32
.clip_x:
        mov bx,[bp+10]                  ; first visible column CX, visible columns SI
        xor cx,cx
        test bx,bx
        jns .left_ok
        sub cx,bx
.left_ok:
        mov si,320
        sub si,bx
        cmp si,16
        jle .right_ok
        mov si,16
.right_ok:
        cmp cx,si
        jl .has_columns
        jmp .done
.has_columns:
        sub si,cx
        mov [spr_cols],si
        mov bx,[bp+8]                   ; first visible row DI, visible rows AX
        xor di,di
        test bx,bx
        jns .top_ok
        sub di,bx
.top_ok: mov ax,192
        sub ax,bx
        cmp ax,dx
        jle .bottom_ok
        mov ax,dx
.bottom_ok:
        cmp di,ax
        jl .has_rows
        jmp .done
.has_rows:
        sub ax,di
        mov [spr_rows],ax
        mov dx,cx                       ; DX = first visible column
        mov ax,di
        mov cl,4
        shl ax,cl                       ; row * 16
        add ax,[bp+6]
        mov si,ax                       ; SI = sprite data of the first visible row
        mov word [spr_step],1
        test byte [bp+4],1
        jz .from_left
        mov word [spr_step],0FFFFh      ; mirrored: read the row right to left
        mov ax,15
        sub ax,dx
        add si,ax
        jmp .dest
.from_left:
        add si,dx
.dest:  mov ax,[bp+8]
        add ax,di
        mov bx,ax
        mov cl,8
        shl ax,cl
        mov cl,6
        shl bx,cl
        add ax,bx                       ; (y + first row) * 320
        add ax,[bp+10]
        add ax,dx
        mov di,ax
.row:   push si
        push di
        mov cx,[spr_cols]
.pixel: mov al,[si]
        add si,[spr_step]
        test al,al
        jz .next_px
        mov [es:di],al
.next_px: inc di
        loop .pixel
        pop di
        pop si
        add di,320
        add si,16
        dec word [spr_rows]
        jnz .row
.done:  pop es
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 8

; ----------------------------------------------------------------------
; Procedure: DrawChar
; Purpose:  One 8x8 glyph drawn with PutPixel. Characters outside "-".."Z" (ASCII 45..90) are blank.
; Inputs:   x, y, ch, colour (pushed in this order)
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawChar:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov ax,[bp+6]
        sub ax,45
        jb .done
        cmp ax,46
        jae .done
        mov cl,3
        shl ax,cl
        add ax,font
        mov si,ax
        xor di,di                       ; DI = row
.row:   mov dl,[si]
        inc si
        xor bx,bx                       ; BX = column
.col:   shl dl,1
        jnc .skip
        mov ax,[bp+10]
        add ax,bx
        push ax
        mov ax,[bp+8]
        add ax,di
        push ax
        push word [bp+4]
        call PutPixel
.skip:  inc bx
        cmp bx,8
        jb .col
        inc di
        cmp di,8
        jb .row
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 8

; ----------------------------------------------------------------------
; Procedure: DrawText
; Purpose:  Zero-terminated string, 8 pixels per character, with DrawChar.
; Inputs:   x, y, string address, colour (pushed in this order)
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawText:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov si,[bp+6]
        mov bx,[bp+10]
.next:  mov al,[si]
        test al,al
        jz .done
        xor ah,ah
        push bx
        push word [bp+8]
        push ax
        push word [bp+4]
        call DrawChar
        add bx,8
        inc si
        jmp .next
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 8

; ----------------------------------------------------------------------
; Procedure: DrawTexts
; Purpose:  A list of (x, y, string, colour) words ended by -1, drawn with DrawText.
; Inputs:   list address (one word)
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawTexts:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov si,[bp+4]
.next:  mov ax,[si]
        cmp ax,-1
        je .done
        push ax
        push word [si+2]
        push word [si+4]
        push word [si+6]
        call DrawText
        add si,8
        jmp .next
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 2

; ----------------------------------------------------------------------
; Procedure: DrawNum
; Purpose:  A 32-bit value as zero-padded decimal. Remainders of repeated division by 10 are pushed
;           on the stack and popped back in reverse order.
; Inputs:   x, y, lo, hi, digits (pushed in this order)
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawNum:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov ax,[bp+8]
        mov dx,[bp+6]
        mov cx,[bp+4]
        mov bx,10
.divide: mov si,ax                      ; DX:AX / 10 in two steps
        mov ax,dx
        xor dx,dx
        div bx
        mov di,ax
        mov ax,si
        div bx
        push dx                         ; remainder = next digit
        mov dx,di
        loop .divide
        mov cx,[bp+4]
        mov si,[bp+12]
.print: pop ax
        add ax,'0'
        push si
        push word [bp+10]
        push ax
        push COL_WHITE
        call DrawChar
        add si,8
        loop .print
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 10

; ----------------------------------------------------------------------
; Procedure: DrawTile
; Purpose:  Draw the tile at a world pixel position (tile corner), scrolled by [cam]. Picks the pipe
;           half and the flag top from the neighbouring tiles.
; Inputs:   wx, wy (pushed in this order)
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawTile:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push word [bp+6]
        push word [bp+4]
        call GetTile
        test ax,ax
        jnz .has_tile
        jmp .done
.has_tile:
        mov bx,ax
        shl bx,1
        mov si,[tile_sprites+bx]
        cmp ax,1                        ; ground: the bottom row is the dark base
        jne .pipe
        cmp word [bp+4],176
        jne .draw
        mov si,tile_road_base
        jmp .draw
.pipe:  cmp ax,6                        ; pipe: lip or body, left or right half
        jne .pole
        xor di,di
        push word [bp+6]
        mov ax,[bp+4]
        sub ax,16
        push ax
        call GetTile
        cmp ax,6
        jne .left
        add di,4
.left:  mov ax,[bp+6]
        sub ax,16
        push ax
        push word [bp+4]
        call GetTile
        cmp ax,6
        jne .pick
        add di,2
.pick:  mov si,[pipe_sprites+di]
        jmp .draw
.pole:  cmp ax,9                        ; top of the pole carries the flag
        jne .draw
        push word [bp+6]
        mov ax,[bp+4]
        sub ax,16
        push ax
        call GetTile
        cmp ax,9
        je .draw
        mov si,tile_flag_top
.draw:  mov ax,[bp+6]
        sub ax,[cam]
        push ax
        push word [bp+4]
        push si
        push 0
        call DrawSprite
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 4

; ----------------------------------------------------------------------
; Procedure: DrawMap
; Purpose:  The 21 visible tile columns (one partial) of rows 1..11, scrolling pixel by pixel.
; Inputs:   [cam]
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawMap:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov si,[cam]
        and si,0FFF0h
        mov cx,21
.col:   mov di,16
.row:   push si
        push di
        call DrawTile
        add di,16
        cmp di,192
        jb .row
        add si,16
        loop .col
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: DrawEnts
; Purpose:  Draw every active record (type<>0) with the sprite of its type, scrolled by [cam].
; Inputs:   none
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawEnts:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov si,ents
        mov cx,8
.each:  mov bx,[si+16]
        test bx,bx
        jz .next
        shl bx,1
        mov ax,[si]
        sub ax,[cam]
        push ax
        push word [si+2]
        push word [ent_sprites+bx]
        push 0
        call DrawSprite
.next:  add si,20
        dec cx
        jnz .each
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: DrawHero
; Purpose:  Mario: pose by state, mirrored when facing left, tall when Super, blinking while
;           invulnerable.
; Inputs:   hero data
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawHero:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        xor ax,ax
        cmp word [hero_vx],0
        je .air
        mov ax,1
.air:   cmp word [on_ground],0
        jne .pose
        mov ax,2
.pose:  mov bx,[hero_hp]
        dec bx
        mov cx,bx
        add bx,bx
        add bx,cx                       ; (hp-1)*3
        add bx,ax
        shl bx,1
        mov si,[hero_sprites+bx]
        mov dx,[face]
        cmp word [hero_hp],2
        jne .blink
        or dx,2
.blink: cmp word [inv],0
        je .draw
        or dx,4
.draw:  mov ax,[hero_x]
        sub ax,2
        sub ax,[cam]
        push ax
        push word [hero_y]
        push si
        push dx
        call DrawSprite
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: DrawScene
; Purpose:  Sky, bottom black strip, tiles, enemies and Mario.
; Inputs:   none
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawScene:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push COL_SKY
        call ClearBuf
        push 0
        push 192
        push 320
        push 8
        push COL_BLACK
        call FillRect
        call DrawMap
        call DrawEnts
        call DrawHero
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: DrawWorld
; Purpose:  Scene plus the HUD.
; Inputs:   none
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawWorld:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        call DrawScene
        call DrawHud
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: DrawHud
; Purpose:  Top 16 pixels: score, coins, world, time, lives and the two hearts.
; Inputs:   score, coins, time, lives, [hero_hp]
; Outputs:  frame buffer
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DrawHud:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push 0
        push 0
        push 320
        push 16
        push COL_BLACK
        call FillRect
        push hud_texts
        call DrawTexts
        push 48
        push 0
        push word [score]
        push word [score+2]
        push 6
        call DrawNum
        push 168
        push 0
        push word [coins]
        push 0
        push 2
        call DrawNum
        push 40
        push 8
        push word [time]
        push 0
        push 3
        call DrawNum
        push 168
        push 8
        push word [lives]
        push 0
        push 2
        call DrawNum
        push 288
        push 0
        push spr_heart
        push 0
        call DrawSprite
        mov ax,spr_heart_empty
        cmp word [hero_hp],2
        jne .second
        mov ax,spr_heart
.second: push 304
        push 0
        push ax
        push 0
        call DrawSprite
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: Flip
; Purpose:  Copy the whole frame buffer to video memory with ONE REP MOVSW.
; Inputs:   none
; Outputs:  video memory (segment A000h)
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
Flip:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push ds
        push es
        mov ax,0A000h
        mov es,ax
        mov ds,[bufseg]
        xor si,si
        xor di,di
        mov cx,32000
        cld
        rep movsw
        pop es
        pop ds
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ---------------------------------------------------------------- start-up helpers
; ----------------------------------------------------------------------
; Procedure: LoadPalette
; Purpose:  Send the palette (R, G, B in the range 0..63) to the video DAC through ports 3C8h and
;           3C9h.
; Inputs:   none
; Outputs:  VGA palette
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
LoadPalette:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov dx,3C8h
        xor al,al
        out dx,al
        inc dx
        mov si,palette
        mov cx,palette_end-palette
.send:  lodsb
        out dx,al
        loop .send
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: BuildXlat
; Purpose:  Build the letter -> palette number table (xtab) from char_map.
; Inputs:   none
; Outputs:  xtab
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
BuildXlat:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push es
        push ds
        pop es
        cld
        mov di,xtab
        mov cx,256
        xor al,al
        rep stosb
        mov si,char_map
.next:  lodsb
        test al,al
        jz .done
        mov bl,al
        xor bh,bh
        lodsb
        mov [xtab+bx],al
        jmp .next
.done:  pop es
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: DecodeSprites
; Purpose:  Turn the ASCII-art sprite letters into palette numbers, in place.
; Inputs:   none
; Outputs:  sprite data
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DecodeSprites:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov si,sprite_data_start
        mov cx,sprite_data_end-sprite_data_start
.next:  mov bl,[si]
        xor bh,bh
        mov al,[xtab+bx]
        mov [si],al
        inc si
        loop .next
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: DecodeLevel
; Purpose:  Turn the level digits "0".."9" into tile codes 0..9, in place.
; Inputs:   none
; Outputs:  original level map
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
DecodeLevel:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov si,lvl
        mov cx,2880
.next:  sub byte [si],'0'
        inc si
        loop .next
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ================================================================ data
keytab          times 128 db 0
state_table     dw s_title,s_play,s_pause,s_dying,s_life,s_win,s_end,s_end
chain_points    dw 100,200,400,500,800,1000,2000,4000,5000,8000
flag_points     dw 5000,5000,5000,5000,2000,800,400,400,100,100
tile_sprites    dw 0,tile_road,tile_barrier,tile_crate,tile_crate,tile_empty,tile_pipe_tl,tile_stair,spr_gear,tile_pole
pipe_sprites    dw tile_pipe_tl,tile_pipe_tr,tile_pipe_bl,tile_pipe_br
ent_sprites     dw 0,spr_cone,spr_tire_walk,spr_tire_shell,spr_tire_shell,spr_fuel,spr_cone_flat
hero_sprites    dw spr_car_stand,spr_car_run,spr_car_jump,spr_super_stand,spr_super_run,spr_super_jump
hero_tpl        dw 34,144,12,16,0,0,0,0,0,0,1,0,0,300   ; x y w h xf yf vx vy ground face hp inv chain time
mush_tpl        dw 0,0,16,16,0,0,0200h,0,5,0
; x, y, w, h, xfrac, yfrac, vx, vy, type, timer   (Goombas = cones, Koopas = tyres, walking left)
enemy_start     dw 272,144,16,16,0,0,0FF00h,0,1,0     ; Goomba pair on the first flat stretch (stomp chain)
                dw 320,144,16,16,0,0,0FF00h,0,1,0
                dw 1440,144,16,16,0,0,0FF00h,0,1,0    ; Goomba on the same stretch as the first Koopa
                dw 2240,144,16,16,0,0,0FF00h,0,1,0    ; Goomba on the same stretch as the second Koopa
                dw 1312,144,16,16,0,0,0FE80h,0,2,0    ; Koopa: its shell can be kicked into the Goomba at 1440
                dw 2400,144,16,16,0,0,0FE80h,0,2,0
                times 20 dw 0
title_texts     dw 88,48,str_name,COL_GOLD, 120,84,str_start,COL_WHITE, 144,100,str_exit,COL_WHITE
                dw 96,120,str_team,COL_TEAL, -1
pause_texts     dw 136,84,str_paused,COL_GOLD, 92,104,str_resume,COL_WHITE, -1
life_texts      dw 124,56,str_world,COL_WHITE, 136,96,str_x,COL_WHITE, 120,128,str_lives_left,COL_GOLD, -1
end_texts       dw 64,76,str_final,COL_WHITE, 64,96,str_coins,COL_WHITE, 64,116,str_time,COL_WHITE
                dw 60,156,str_enter,COL_TEAL, -1
hud_texts       dw 0,0,str_score,COL_GOLD, 112,0,str_coins_x,COL_GOLD, 208,0,str_world,COL_GOLD
                dw 0,8,str_time,COL_GOLD, 112,8,str_lives_x,COL_GOLD, 232,8,str_health,COL_GOLD, -1
str_name        db "SUPER CARIO ENGINE",0
str_start       db "START GAME",0
str_exit        db "EXIT",0
str_team        db "NISHA AND FATIMA",0
str_paused      db "PAUSED",0
str_resume      db "PRESS P TO RESUME",0
str_world       db "WORLD 1-1",0
str_x           db "X",0
str_lives_left  db "LIVES LEFT",0
str_over        db "G A M E   O V E R",0
str_done        db "LEVEL COMPLETE",0
str_final       db "FINAL SCORE",0
str_coins       db "COINS",0
str_time        db "TIME",0
str_bonus       db "TIME BONUS",0
str_enter       db "PRESS ENTER FOR THE TITLE",0
str_score       db "SCORE",0
str_coins_x     db "COINS X",0
str_lives_x     db "LIVES X",0
str_health      db "HEALTH",0
dummy_wall      db 1
dummy_sky       db 0

; letter -> palette index (letter, index), 0 ends the list
char_map:
        db 'k', 1,  'B', 2,  'b', 3,  'w', 4,  'c', 5,  'y', 6
        db 'p', 7,  't', 8,  'h', 9,  'O',10,  'G',11,  'D',12
        db 'R',13,  'r',14,  'l',15
        db 'A',29,  'a',30,  'Y',31,  'E',32,  'S',33,  'L',34
        db 'P',36,  'V',37
        db 0

; palette: R,G,B (0..63) -- index shown in the comment
palette:
        db  0,  0,  0           ;  0 transparent / black
        db  4,  3, 14           ;  1 k  outline (deep navy)
        db 22, 46, 63           ;  2 B  car body (sky blue)
        db 10, 28, 54           ;  3 b  car body shade
        db 63, 63, 63           ;  4 w  white
        db 28, 56, 63           ;  5 c  glass (cyan)
        db 63, 58, 16           ;  6 y  headlight yellow
        db 63, 14, 44           ;  7 p  hot-pink stripe / heart
        db  5,  5,  9           ;  8 t  tyre
        db 38, 40, 52           ;  9 h  hub / concrete grey
        db 63, 34,  4           ; 10 O  cone orange
        db 63, 52,  8           ; 11 G  gold
        db 42, 28,  4           ; 12 D  dark gold
        db 58,  8, 14           ; 13 R  red
        db 34,  4, 10           ; 14 r  dark red
        db  4, 58, 52           ; 15 l  neon teal
        db  2,  1, 10           ; 16 unused
        db  3,  2, 13           ; 17 unused
        db  5,  3, 17           ; 18 unused
        db  8,  4, 21           ; 19 unused
        db 12,  5, 25           ; 20 unused
        db 17,  6, 28           ; 21 sky
        db 24,  8, 31           ; 22 unused
        db 34, 10, 34           ; 23 unused
        db 30, 30, 44           ; 24 unused
        db 60, 58, 48           ; 25 unused
        db 44, 42, 40           ; 26 unused
        db 10,  5, 20           ; 27 unused
        db 60, 50, 20           ; 28 unused
        db 12, 12, 18           ; 29 A  asphalt
        db 18, 18, 26           ; 30 a  asphalt (light speck)
        db 63, 56,  8           ; 31 Y  lane-line yellow
        db 52, 52, 58           ; 32 E  road edge
        db 20, 22, 30           ; 33 S  pole
        db 63, 60, 34           ; 34 L  lamp glow
        db 63, 10, 46           ; 35 unused
        db 40, 20, 60           ; 36 P  stair purple
        db 24, 10, 40           ; 37 V  stair shade / empty heart
palette_end:

font:                           ; 8x8 glyphs for ASCII 45 ("-") to 90 ("Z"), one byte per row
        db 000h,000h,000h,07Ch,000h,000h,000h,000h          ; -
        db 000h,000h,000h,000h,000h,030h,030h,000h          ; .
        db 000h,000h,000h,000h,000h,000h,000h,000h          ; /
        db 038h,044h,04Ch,054h,064h,044h,038h,000h          ; 0
        db 010h,030h,010h,010h,010h,010h,038h,000h          ; 1
        db 038h,044h,004h,008h,010h,020h,07Ch,000h          ; 2
        db 038h,044h,004h,018h,004h,044h,038h,000h          ; 3
        db 008h,018h,028h,048h,07Ch,008h,008h,000h          ; 4
        db 07Ch,040h,078h,004h,004h,044h,038h,000h          ; 5
        db 038h,040h,040h,078h,044h,044h,038h,000h          ; 6
        db 07Ch,004h,008h,010h,020h,020h,020h,000h          ; 7
        db 038h,044h,044h,038h,044h,044h,038h,000h          ; 8
        db 038h,044h,044h,03Ch,004h,004h,038h,000h          ; 9
        db 000h,010h,010h,000h,010h,010h,000h,000h          ; :
        db 000h,000h,000h,000h,000h,000h,000h,000h          ; ;
        db 000h,000h,000h,000h,000h,000h,000h,000h          ; <
        db 000h,000h,000h,000h,000h,000h,000h,000h          ; =
        db 040h,020h,010h,008h,010h,020h,040h,000h          ; >
        db 000h,000h,000h,000h,000h,000h,000h,000h          ; ?
        db 000h,000h,000h,000h,000h,000h,000h,000h          ; @
        db 038h,044h,044h,07Ch,044h,044h,044h,000h          ; A
        db 078h,044h,044h,078h,044h,044h,078h,000h          ; B
        db 038h,044h,040h,040h,040h,044h,038h,000h          ; C
        db 078h,044h,044h,044h,044h,044h,078h,000h          ; D
        db 07Ch,040h,040h,078h,040h,040h,07Ch,000h          ; E
        db 07Ch,040h,040h,078h,040h,040h,040h,000h          ; F
        db 038h,044h,040h,05Ch,044h,044h,038h,000h          ; G
        db 044h,044h,044h,07Ch,044h,044h,044h,000h          ; H
        db 038h,010h,010h,010h,010h,010h,038h,000h          ; I
        db 01Ch,008h,008h,008h,008h,048h,030h,000h          ; J
        db 044h,048h,050h,060h,050h,048h,044h,000h          ; K
        db 040h,040h,040h,040h,040h,040h,07Ch,000h          ; L
        db 044h,06Ch,054h,054h,044h,044h,044h,000h          ; M
        db 044h,064h,054h,04Ch,044h,044h,044h,000h          ; N
        db 038h,044h,044h,044h,044h,044h,038h,000h          ; O
        db 078h,044h,044h,078h,040h,040h,040h,000h          ; P
        db 038h,044h,044h,044h,054h,048h,034h,000h          ; Q
        db 078h,044h,044h,078h,050h,048h,044h,000h          ; R
        db 03Ch,040h,040h,038h,004h,004h,078h,000h          ; S
        db 07Ch,010h,010h,010h,010h,010h,010h,000h          ; T
        db 044h,044h,044h,044h,044h,044h,038h,000h          ; U
        db 044h,044h,044h,044h,044h,028h,010h,000h          ; V
        db 044h,044h,044h,054h,054h,06Ch,044h,000h          ; W
        db 044h,044h,028h,010h,028h,044h,044h,000h          ; X
        db 044h,044h,028h,010h,010h,010h,010h,000h          ; Y
        db 07Ch,004h,008h,010h,020h,040h,07Ch,000h          ; Z

sprite_data_start:
spr_car_stand:
        db "................"
        db "................"
        db "................"
        db "....kkkkkkk....."
        db "...kBBBBBBBkk..."
        db "..kBccwcccBk...."
        db ".kBBcccccccBBk.."
        db "kBBBBBBBBBBBBBBk"
        db "kBBwwBBBBBBBBBBk"
        db "rBBBBBBBBBBBBByk"
        db "kpppppppppppppyk"
        db "kbbbbbbbbbbbbbbk"
        db "..tttt....tttt.."
        db ".tthhtt..tthhtt."
        db ".tthhtt..tthhtt."
        db "..tttt....tttt.."

spr_car_run:
        db "................"
        db "................"
        db "................"
        db "....kkkkkkk....."
        db "...kBBBBBBBkk..."
        db "..kBccwcccBk...."
        db ".kBBcccccccBBk.."
        db "kBBBBBBBBBBBBBBk"
        db "kBBwwBBBBBBBBBBk"
        db "rBBBBBBBBBBBBByk"
        db "kpppppppppppppyk"
        db "kbbbbbbbbbbbbbbk"
        db "..tttt....tttt.."
        db ".thtttt..thtttt."
        db ".ttttht..ttttht."
        db "..tttt....tttt.."

spr_car_jump:
        db "................"
        db "................"
        db "................"
        db "....kkkkkkk....."
        db "...kBBBBBBBkk..."
        db "..kBccwcccBk...."
        db ".kBBcccccccBBk.."
        db "kBBBBBBBBBBBBBBk"
        db "kBBwwBBBBBBBBBBk"
        db "rBBBBBBBBBBBBByk"
        db "kpppppppppppppyk"
        db "kbbbbbbbbbbbbbbk"
        db "...hh......hh..."
        db "..tttt....tttt.."
        db ".tthhtt..tthhtt."
        db "..tttt....tttt.."

spr_super_stand:
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "......llll......"
        db "....kkkkkkkk...."
        db "...kBBBBBBBBk..."
        db "...kBwBBBBBBk..."
        db "..kBBBBBBBBBBk.."
        db "..kBBBBBBBBBBk.."
        db "..kBBBBBBBBBBk.."
        db "..kbbbbbbbbbbk.."
        db "..kkkkkkkkkkkk.."
        db "..kBBBBBBBBBBk.."
        db "..kBccccccccBk.."
        db "..kBccwcccccBk.."
        db "..kBccccccccBk.."
        db "..kBccccccccBk.."
        db "..kBBBBBBBBBBk.."
        db "..kBBBBBBBBBBk.."
        db ".kBBBBBBBBBBBBk."
        db ".kBBBBBBBBBBBBk."
        db "kBBBBBBBBBBBBBBk"
        db "kBBwwBBBBBBBBBBk"
        db "rBBBBBBBBBBBBByk"
        db "kpppppppppppppyk"
        db "kbbbbbbbbbbbbbbk"
        db "..tttt....tttt.."
        db ".tthhtt..tthhtt."
        db ".tthhtt..tthhtt."
        db "..tttt....tttt.."

spr_cone:
        db "................"
        db "................"
        db "......kkkk......"
        db ".....kOOOOk....."
        db ".....kOOOOk....."
        db "....kOOwwOOk...."
        db "....kwwwwwwk...."
        db "...kOOOOOOOOk..."
        db "...kOwkOOkwOk..."
        db "...kOOOOOOOOk..."
        db "..kwwwwwwwwwwk.."
        db "..kOOOOOOOOOOk.."
        db ".kOOOOOOOOOOOOk."
        db ".kkkkkkkkkkkkkk."
        db "..tttt....tttt.."
        db "..tttt....tttt.."

spr_cone_flat:
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "..kkkkkkkkkkkk.."
        db ".kOOwwwwwwOOOOk."
        db ".kOOOOOOOOOOOOk."
        db ".kkkkkkkkkkkkkk."

spr_tire_walk:
        db "................"
        db ".....kkkkkk....."
        db "...kkttttttkk..."
        db "..kttttttttttk.."
        db ".kttwwtttwwttk.."
        db ".kttwktttwkttk.."
        db "kttttttttttttttk"
        db "kttwwhhhhhhwwttk"
        db "kttwhhllllhhwttk"
        db "kttwhhllllhhwttk"
        db ".kttwwhhhhwwttk."
        db ".kttttwwwwttttk."
        db "..kttttttttttk.."
        db "...kkttttttkk..."
        db "....tt....tt...."
        db "...tttt..tttt..."

spr_tire_shell:
        db "................"
        db ".....kkkkkk....."
        db "...kkttttttkk..."
        db "..kttttttttttk.."
        db ".kttttwwwwttttk."
        db ".kttwwhhhhwwttk."
        db "kttwhhllllhhwttk"
        db "kttwhlpppplhwttk"
        db "kttwhlpppplhwttk"
        db "kttwhhllllhhwttk"
        db ".kttwwhhhhwwttk."
        db ".kttttwwwwttttk."
        db "..kttttttttttk.."
        db "...kkttttttkk..."
        db ".....kkkkkk....."
        db "................"

spr_fuel:
        db "................"
        db "................"
        db "................"
        db "......kkkkk....."
        db "......kyyyk....."
        db "....kkkkkkkkk..."
        db "...kRRRRRRRRRk.."
        db "...kRwwRRRRRRk.."
        db "...kRRRRRRRRRk.."
        db "...kRRwwwwwRRk.."
        db "...kRRwkkkwRRk.."
        db "...kRRwwwwwRRk.."
        db "...kRRRRRRRRRk.."
        db "...krrrrrrrrrk.."
        db "...krrrrrrrrrk.."
        db "...kkkkkkkkkkk.."

spr_gear:
        db "................"
        db "......kkkk......"
        db "...kk.kGGk.kk..."
        db "..kGGkkGGkkGGk.."
        db "..kGGGGGGGGGGk.."
        db "...kGGkkkkGGk..."
        db ".kkGGkwwwwkGGkk."
        db "kGGGGkwDDwkGGGGk"
        db "kGGGGkwDDwkGGGGk"
        db ".kkGGkwwwwkGGkk."
        db "...kGGkkkkGGk..."
        db "..kGGGGGGGGGGk.."
        db "..kGGkkGGkkGGk.."
        db "...kk.kGGk.kk..."
        db "......kkkk......"
        db "................"

tile_road:
        db "EEEEEEEEEEEEEEEE"
        db "aaaaaaaaaaaaaaaa"
        db "AAYYYYYYYYAAAAAA"
        db "AAYYYYYYYYAAAAAA"
        db "AAAAAAAAAAAAAAAA"
        db "AAAAAAAaAAAAAAAA"
        db "AAAAAAAAAAAAAAAA"
        db "AAaAAAAAAAAAaAAA"
        db "AAAAAAAAAAAAAAAA"
        db "AAAAAAAAaAAAAAAA"
        db "AAAAAAAAAAAAAAAA"
        db "AaAAAAAAAAAAAAAa"
        db "AAAAAAAAAAAAAAAA"
        db "AAAAAAAaAAAAAAAA"
        db "AAAAAAAAAAAAAAAA"
        db "AAAAAAAAAAAAAAAA"

tile_road_base:
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkAkkkkkkkkkAkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkAkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"
        db "kkkkkkkkkkkkkkkk"

tile_barrier:
        db "kkkkkkkkkkkkkkkk"
        db "khhhhhhhkhhhhhhk"
        db "khhhhhhhkhhhhhhk"
        db "khhhhhhhkhhhhhhk"
        db "kkkkkkkkkkkkkkkk"
        db "khhhkhhhhhhkhhhk"
        db "khhhkhhhhhhkhhhk"
        db "khhhkhhhhhhkhhhk"
        db "kkkkkkkkkkkkkkkk"
        db "khhhhhhhkhhhhhhk"
        db "khhhhhhhkhhhhhhk"
        db "khhhhhhhkhhhhhhk"
        db "kkkkkkkkkkkkkkkk"
        db "khhhkhhhhhhkhhhk"
        db "khhhkhhhhhhkhhhk"
        db "khhhkhhhhhhkhhhk"

tile_crate:
        db "kkkkkkkkkkkkkkkk"
        db "kGGGGGGGGGGGGGGk"
        db "kGkGGGGGGGGGGkGk"
        db "kGGGGkkkkkkGGGGk"
        db "kGGGkkGGGGkkGGGk"
        db "kGGGGGGGGGkkGGGk"
        db "kGGGGGGGGkkGGGGk"
        db "kGGGGGGkkkGGGGGk"
        db "kGGGGGGkkGGGGGGk"
        db "kGGGGGGkkGGGGGGk"
        db "kGGGGGGGGGGGGGGk"
        db "kGGGGGGkkGGGGGGk"
        db "kGGGGGGkkGGGGGGk"
        db "kGkGGGGGGGGGGkGk"
        db "kDDDDDDDDDDDDDDk"
        db "kkkkkkkkkkkkkkkk"

tile_empty:
        db "kkkkkkkkkkkkkkkk"
        db "kDDDDDDDDDDDDDDk"
        db "kDkDDDDDDDDDDkDk"
        db "kDDDDDDDDDDDDDDk"
        db "kDDDDDDDDDDDDDDk"
        db "kDDDDDDDDDDDDDDk"
        db "kDDDDDDDDDDDDDDk"
        db "kDDDDDDDDDDDDDDk"
        db "kDDDDDDDDDDDDDDk"
        db "kDDDDDDDDDDDDDDk"
        db "kDDDDDDDDDDDDDDk"
        db "kDDDDDDDDDDDDDDk"
        db "kDDDDDDDDDDDDDDk"
        db "kDkDDDDDDDDDDkDk"
        db "kDDDDDDDDDDDDDDk"
        db "kkkkkkkkkkkkkkkk"

tile_stair:
        db "kkkkkkkkkkkkkkkk"
        db "kcccccccccccccck"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kcPPPPPPPPPPPPPk"
        db "kVVVVVVVVVVVVVVk"
        db "kkkkkkkkkkkkkkkk"

tile_pole:
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."

tile_pipe_tl:
        db "kkkkkkkkkkkkkkkk"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kcllllllllllllll"
        db "kkkkkkkkkkkkkkkk"

tile_pipe_tr:
        db "kkkkkkkkkkkkkkkk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "llllllllllllllbk"
        db "kkkkkkkkkkkkkkkk"

tile_pipe_bl:
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"
        db "..kcllllllllllll"

tile_pipe_br:
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."
        db "llllllllllllbk.."

tile_flag_top:
        db "......kSk......."
        db "......kSkwkwkwkw"
        db "......kSkkwkwkwk"
        db "......kSkwkwkwkw"
        db "......kSkkwkwkwk"
        db "......kSkwkwkwkw"
        db "......kSkkwkwkwk"
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."
        db "......kSk......."

spr_super_run:   ; wheels turned
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "......llll......"
        db "....kkkkkkkk...."
        db "...kBBBBBBBBk..."
        db "...kBwBBBBBBk..."
        db "..kBBBBBBBBBBk.."
        db "..kBBBBBBBBBBk.."
        db "..kBBBBBBBBBBk.."
        db "..kbbbbbbbbbbk.."
        db "..kkkkkkkkkkkk.."
        db "..kBBBBBBBBBBk.."
        db "..kBccccccccBk.."
        db "..kBccwcccccBk.."
        db "..kBccccccccBk.."
        db "..kBccccccccBk.."
        db "..kBBBBBBBBBBk.."
        db "..kBBBBBBBBBBk.."
        db ".kBBBBBBBBBBBBk."
        db ".kBBBBBBBBBBBBk."
        db "kBBBBBBBBBBBBBBk"
        db "kBBwwBBBBBBBBBBk"
        db "rBBBBBBBBBBBBByk"
        db "kpppppppppppppyk"
        db "kbbbbbbbbbbbbbbk"
        db "..tttt....tttt.."
        db ".thtttt..thtttt."
        db ".ttttht..ttttht."
        db "..tttt....tttt.."

spr_super_jump:   ; wheels on struts
        db "................"
        db "................"
        db "................"
        db "................"
        db "................"
        db "......llll......"
        db "....kkkkkkkk...."
        db "...kBBBBBBBBk..."
        db "...kBwBBBBBBk..."
        db "..kBBBBBBBBBBk.."
        db "..kBBBBBBBBBBk.."
        db "..kBBBBBBBBBBk.."
        db "..kbbbbbbbbbbk.."
        db "..kkkkkkkkkkkk.."
        db "..kBBBBBBBBBBk.."
        db "..kBccccccccBk.."
        db "..kBccwcccccBk.."
        db "..kBccccccccBk.."
        db "..kBccccccccBk.."
        db "..kBBBBBBBBBBk.."
        db "..kBBBBBBBBBBk.."
        db ".kBBBBBBBBBBBBk."
        db ".kBBBBBBBBBBBBk."
        db "kBBBBBBBBBBBBBBk"
        db "kBBwwBBBBBBBBBBk"
        db "rBBBBBBBBBBBBByk"
        db "kpppppppppppppyk"
        db "kbbbbbbbbbbbbbbk"
        db "...hh......hh..."
        db "..tttt....tttt.."
        db ".tthhtt..tthhtt."
        db "..tttt....tttt.."

spr_heart:   ; health icon, filled
        db "................"
        db "..kkkk....kkkk.."
        db ".kppppkkkkppppk."
        db "kppwwppppppppppk"
        db "kpwwpppppppppppk"
        db "kppppppppppppppk"
        db "kppppppppppppppk"
        db ".kppppppppppppk."
        db "..kppppppppppk.."
        db "...kppppppppk..."
        db "....kppppppk...."
        db ".....kppppk....."
        db "......kppk......"
        db ".......kk......."
        db "................"
        db "................"

spr_heart_empty:   ; health icon, empty
        db "................"
        db "..kkkk....kkkk.."
        db ".kVVVVkkkkVVVVk."
        db "kVVVVVVVVVVVVVVk"
        db "kVVVVVVVVVVVVVVk"
        db "kVVVVVVVVVVVVVVk"
        db "kVVVVVVVVVVVVVVk"
        db ".kVVVVVVVVVVVVk."
        db "..kVVVVVVVVVVk.."
        db "...kVVVVVVVVk..."
        db "....kVVVVVVk...."
        db ".....kVVVVk....."
        db "......kVVk......"
        db ".......kk......."
        db "................"
        db "................"

sprite_data_end:

lvl:                            ; 0 sky 1 ground 2 brick 3 ?coin 4 ?mushroom 5 empty 6 pipe 7 stair 8 coin 9 pole
        db "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"      ; row  0
        db "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"      ; row  1
        db "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000900000000000000000000000"      ; row  2
        db "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000900000000000000000000000"      ; row  3
        db "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000900000000000000000000000"      ; row  4
        db "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000900000000000000000000000"      ; row  5
        db "000000000000300000002423200000000000000000000000000000000000888000000000000000000000000000224230000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000700000900000000000000000000000"      ; row  6
        db "000000000000000000000000000000000000000000000000008880000000000000000000000066000000000000000000000000000000008880000000000000000066000000000000000000000000000088800000000000000000000000000000000000000000000007700000900000000000000000000000"      ; row  7
        db "000000000000000000000000000088800000660000000000000000000000000000000000000066000000000000000000000088800000000000000000000000000066000000000000000000000000000000000000000000000000000000000000000000000000000077700000900000000000000000000000"      ; row  8
        db "000000000000000000000000000000000000660000000000000000000000000000000000000066000000000000000000000000000000000000000000000000000066000000000000000000000000000000000000000000000000000000000000000000000000000777700000700000000000000000000000"      ; row  9
        db "111111111111111111111111111111111111111111111111110001111111111111111111111111111111111111111111111111111111110001111111111111111111111111111111111111111111111111111111110011111111111111111111111111111111111111111111111111111111111111111111"      ; row 10
        db "111111111111111111111111111111111111111111111111110001111111111111111111111111111111111111111111111111111111110001111111111111111111111111111111111111111111111111111111110011111111111111111111111111111111111111111111111111111111111111111111"      ; row 11


; ---------------------------------------------------------------- variables (zero-filled)
hero_x          dw 0                    ; the 14 hero words must stay together, in this order
hero_y          dw 0
hero_w          dw 0
hero_h          dw 0
hero_xf         dw 0
hero_yf         dw 0
hero_vx         dw 0
hero_vy         dw 0
on_ground       dw 0
face            dw 0
hero_hp         dw 0
inv             dw 0
chain           dw 0
time            dw 0
prevfeet        dw 0
score           dw 0,0
coins           dw 0
lives           dw 0
bonus           dw 0
cam             dw 0
lastsec         dw 0
dtm             dw 0
ticks           dw 0
state           dw 0
menu            dw 0
bufseg          dw 0
old_int8        dw 0,0
old_int9        dw 0,0
spr_cols        dw 0
spr_rows        dw 0
spr_step        dw 0
xtab            times 256 db 0
map             times 2880 db 0
ents            times 160 db 0
