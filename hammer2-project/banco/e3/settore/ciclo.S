/*
 * ciclo.S -- E3: settore di avvio di prova (real mode, niente BTX). Ripete il ciclo del conto alla rovescia del
 * loader: int 0x15/AH=0x86 (50 ms), int 0x1a/AH=0x02, int 0x16/AH=0x01; ogni 20 giri scrive un carattere sulla
 * seriale COM1 (0x3f8) e ogni 400 giri un a capo, cosi' si vede se il BIOS va avanti o si pianta.
 * Con RIMAPPA=1 programma il PIC come BTX (master 0x20, slave 0x28) e mette nei vettori 0x20-0x2f degli stub
 * che inoltrano al vettore del BIOS (8-0xf, 0x70-0x77) come int_hwr di BTX.   [claude 06/12/2026]
 */
	.code16
	.text
	.globl	start
start:
	cli
	xorw	%ax,%ax
	movw	%ax,%ds
	movw	%ax,%es
	movw	%ax,%ss
	movw	$0x7000,%sp
	sti
#if RIMAPPA
	cli
	movw	$0x20*4,%di
	movw	$intr20,%bx
	movw	$16,%cx
1:	movw	%bx,(%di)
	movw	$0,2(%di)
	addw	$4,%di
	addw	$4,%bx
	loop	1b
	/* PIC: ICW1-ICW4, basi 0x20/0x28 (come setpic di BTX) */
	inb	$0x21,%al
	movb	%al,%dl
	inb	$0xa1,%al
	movb	%al,%dh
	movb	$0x11,%al
	outb	%al,$0x20
	outb	%al,$0xa0
	movb	$0x20,%al
	outb	%al,$0x21
	movb	$0x28,%al
	outb	%al,$0xa1
	movb	$0x04,%al
	outb	%al,$0x21
	movb	$0x02,%al
	outb	%al,$0xa1
	movb	$0x01,%al
	outb	%al,$0x21
	outb	%al,$0xa1
	movb	%dl,%al
	outb	%al,$0x21
	movb	%dh,%al
	outb	%al,$0xa1
	sti
#endif
	movb	$'S',%al
	call	putc
	xorw	%si,%si
giro:
	movb	$0x86,%ah		/* attesa 50000 us */
	xorw	%cx,%cx
	movw	$50000,%dx
	int	$0x15
	movb	$0x02,%ah		/* ora dell'RTC */
	int	$0x1a
	movb	$0x01,%ah		/* tasto pronto? */
	int	$0x16
	incw	%si
	movw	%si,%ax
	xorw	%dx,%dx
	movw	$20,%bx
	divw	%bx
	testw	%dx,%dx
	jnz	giro
	movb	$'.',%al
	call	putc
	movw	%si,%ax
	xorw	%dx,%dx
	movw	$400,%bx
	divw	%bx
	testw	%dx,%dx
	jnz	giro
	movb	$'\r',%al
	call	putc
	movb	$'\n',%al
	call	putc
	jmp	giro

putc:	pushw	%dx
	pushw	%ax
	movw	$0x3fd,%dx
2:	inb	%dx,%al
	testb	$0x20,%al
	jz	2b
	popw	%ax
	movw	$0x3f8,%dx
	outb	%al,%dx
	popw	%dx
	ret

#if RIMAPPA
/* stub come intr20/int_hwr di BTX */
intr20:	pushw	$0x8
	jmp	int_hwr
	pushw	$0x9
	jmp	int_hwr
	pushw	$0xa
	jmp	int_hwr
	pushw	$0xb
	jmp	int_hwr
	pushw	$0xc
	jmp	int_hwr
	pushw	$0xd
	jmp	int_hwr
	pushw	$0xe
	jmp	int_hwr
	pushw	$0xf
	jmp	int_hwr
	pushw	$0x70
	jmp	int_hwr
	pushw	$0x71
	jmp	int_hwr
	pushw	$0x72
	jmp	int_hwr
	pushw	$0x73
	jmp	int_hwr
	pushw	$0x74
	jmp	int_hwr
	pushw	$0x75
	jmp	int_hwr
	pushw	$0x76
	jmp	int_hwr
	pushw	$0x77
	jmp	int_hwr
int_hwr:
	push	%ax
	push	%ds
	push	%bp
	mov	%sp,%bp
	xchg	%bx,6(%bp)
	xor	%ax,%ax
	shl	$2,%bx
	mov	%ax,%ds
	mov	(%bx),%ax
	mov	2(%bx),%bx
	xchg	%ax,4(%bp)
	xchg	%bx,6(%bp)
	pop	%bp
	pop	%ds
	lret
#endif
	.org	510
	.byte	0x55,0xaa
