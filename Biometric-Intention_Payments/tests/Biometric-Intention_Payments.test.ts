import { describe, it, expect, beforeEach } from 'vitest';

// Mock Clarity contract functions for testing
class MockClarityContract {
  constructor() {
    this.data = {
      nextPaymentId: 1,
      contractPaused: false,
      currentTime: 0,
      paymentIntentions: new Map(),
      userBiometricTemplates: new Map(),
      authorizedValidators: new Map(),
    };
  }

  // Helper functions
  getCurrentTime() {
    return this.data.currentTime;
  }

  incrementTime() {
    this.data.currentTime += 1;
  }

  advanceTime(units) {
    this.data.currentTime += units;
    return { success: true, value: this.data.currentTime };
  }

  // Contract functions
  registerBiometricTemplate(user, templateHash) {
    if (this.data.contractPaused) {
      return { success: false, error: 'ERR_NOT_AUTHORIZED' };
    }
    if (!templateHash || templateHash.length === 0) {
      return { success: false, error: 'ERR_INVALID_BIOMETRIC_HASH' };
    }

    this.incrementTime();
    this.data.userBiometricTemplates.set(user, {
      templateHash,
      registrationTime: this.getCurrentTime(),
      active: true,
    });

    return { success: true, value: true };
  }

  addValidator(owner, validator) {
    if (owner !== 'CONTRACT_OWNER') {
      return { success: false, error: 'ERR_NOT_AUTHORIZED' };
    }
    this.data.authorizedValidators.set(validator, true);
    this.incrementTime();
    return { success: true, value: true };
  }

  createPaymentIntention(user, recipient, amount, biometricHash, expiryDuration, memo) {
    // Validation
    if (this.data.contractPaused) {
      return { success: false, error: 'ERR_NOT_AUTHORIZED' };
    }
    if (amount < 1000) {
      return { success: false, error: 'ERR_INSUFFICIENT_BALANCE' };
    }
    if (expiryDuration > 144) {
      return { success: false, error: 'ERR_PAYMENT_EXPIRED' };
    }
    if (!biometricHash || biometricHash.length === 0) {
      return { success: false, error: 'ERR_INVALID_BIOMETRIC_HASH' };
    }

    // Check user has registered biometric template
    const userTemplate = this.data.userBiometricTemplates.get(user);
    if (!userTemplate || !userTemplate.active) {
      return { success: false, error: 'ERR_NOT_AUTHORIZED' };
    }

    const paymentId = this.data.nextPaymentId;
    const currentTime = this.getCurrentTime();
    
    this.incrementTime();
    
    this.data.paymentIntentions.set(paymentId, {
      payer: user,
      recipient,
      amount,
      biometricHash,
      creationTime: this.getCurrentTime(),
      expiryTime: currentTime + expiryDuration,
      executed: false,
      memo,
    });

    this.data.nextPaymentId += 1;
    return { success: true, value: paymentId };
  }

  executePayment(validator, paymentId, biometricProof) {
    const payment = this.data.paymentIntentions.get(paymentId);
    if (!payment) {
      return { success: false, error: 'ERR_PAYMENT_NOT_FOUND' };
    }

    if (payment.executed) {
      return { success: false, error: 'ERR_PAYMENT_ALREADY_EXECUTED' };
    }

    if (this.getCurrentTime() > payment.expiryTime) {
      return { success: false, error: 'ERR_PAYMENT_EXPIRED' };
    }

    if (!this.data.authorizedValidators.get(validator)) {
      return { success: false, error: 'ERR_NOT_AUTHORIZED' };
    }

    if (biometricProof !== payment.biometricHash) {
      return { success: false, error: 'ERR_BIOMETRIC_MISMATCH' };
    }

    this.incrementTime();
    payment.executed = true;
    return { success: true, value: true };
  }

  getPaymentIntention(paymentId) {
    return this.data.paymentIntentions.get(paymentId) || null;
  }

  isPaymentValid(paymentId) {
    const payment = this.data.paymentIntentions.get(paymentId);
    if (!payment) return false;
    
    return !payment.executed && this.getCurrentTime() <= payment.expiryTime;
  }

  getContractInfo() {
    return {
      owner: 'CONTRACT_OWNER',
      paused: this.data.contractPaused,
      nextPaymentId: this.data.nextPaymentId,
      currentTime: this.data.currentTime,
      minPaymentAmount: 1000,
      maxExpiryDuration: 144,
    };
  }
}

describe('Biometric Intention Payments Contract', () => {
  let contract;
  const OWNER = 'CONTRACT_OWNER';
  const USER1 = 'SP1HTBVD3JG9C05J7HBJTHGR0GGW7KXW28M5JS8QE';
  const USER2 = 'SP2HTBVD3JG9C05J7HBJTHGR0GGW7KXW28M5JS8QF';
  const VALIDATOR = 'SP3HTBVD3JG9C05J7HBJTHGR0GGW7KXW28M5JS8QG';
  const BIOMETRIC_HASH = 'abcdef1234567890abcdef1234567890abcdef12';

  beforeEach(() => {
    contract = new MockClarityContract();
  });

  describe('Contract Initialization', () => {
    it('should initialize with correct default values', () => {
      const info = contract.getContractInfo();
      expect(info.owner).toBe(OWNER);
      expect(info.paused).toBe(false);
      expect(info.nextPaymentId).toBe(1);
      expect(info.currentTime).toBe(0);
      expect(info.minPaymentAmount).toBe(1000);
      expect(info.maxExpiryDuration).toBe(144);
    });
  });

  describe('Biometric Template Management', () => {
    it('should register biometric template successfully', () => {
      const result = contract.registerBiometricTemplate(USER1, BIOMETRIC_HASH);
      expect(result.success).toBe(true);
      expect(contract.getCurrentTime()).toBe(1);
    });

    it('should fail to register empty biometric hash', () => {
      const result = contract.registerBiometricTemplate(USER1, '');
      expect(result.success).toBe(false);
      expect(result.error).toBe('ERR_INVALID_BIOMETRIC_HASH');
    });
  });

  describe('Validator Management', () => {
    it('should add validator successfully by owner', () => {
      const result = contract.addValidator(OWNER, VALIDATOR);
      expect(result.success).toBe(true);
    });

    it('should fail to add validator by non-owner', () => {
      const result = contract.addValidator(USER1, VALIDATOR);
      expect(result.success).toBe(false);
      expect(result.error).toBe('ERR_NOT_AUTHORIZED');
    });
  });

  describe('Payment Intention Creation', () => {
    beforeEach(() => {
      contract.registerBiometricTemplate(USER1, BIOMETRIC_HASH);
    });

    it('should create payment intention successfully', () => {
      const result = contract.createPaymentIntention(
        USER1, 
        USER2, 
        2000, 
        BIOMETRIC_HASH, 
        100, 
        'Test payment'
      );
      expect(result.success).toBe(true);
      expect(result.value).toBe(1);
    });

    it('should fail with insufficient amount', () => {
      const result = contract.createPaymentIntention(
        USER1, 
        USER2, 
        500, 
        BIOMETRIC_HASH, 
        100, 
        'Test payment'
      );
      expect(result.success).toBe(false);
      expect(result.error).toBe('ERR_INSUFFICIENT_BALANCE');
    });

    it('should fail without registered biometric template', () => {
      const result = contract.createPaymentIntention(
        USER2, 
        USER1, 
        2000, 
        BIOMETRIC_HASH, 
        100, 
        'Test payment'
      );
      expect(result.success).toBe(false);
      expect(result.error).toBe('ERR_NOT_AUTHORIZED');
    });

    it('should fail with excessive expiry duration', () => {
      const result = contract.createPaymentIntention(
        USER1, 
        USER2, 
        2000, 
        BIOMETRIC_HASH, 
        200, 
        'Test payment'
      );
      expect(result.success).toBe(false);
      expect(result.error).toBe('ERR_PAYMENT_EXPIRED');
    });
  });

  describe('Payment Execution', () => {
    beforeEach(() => {
      contract.registerBiometricTemplate(USER1, BIOMETRIC_HASH);
      contract.addValidator(OWNER, VALIDATOR);
      contract.createPaymentIntention(USER1, USER2, 2000, BIOMETRIC_HASH, 100, 'Test payment');
    });

    it('should execute payment successfully with correct biometric proof', () => {
      const result = contract.executePayment(VALIDATOR, 1, BIOMETRIC_HASH);
      expect(result.success).toBe(true);
    });

    it('should fail with incorrect biometric proof', () => {
      const result = contract.executePayment(VALIDATOR, 1, 'wrong_hash');
      expect(result.success).toBe(false);
      expect(result.error).toBe('ERR_BIOMETRIC_MISMATCH');
    });

    it('should fail with unauthorized validator', () => {
      const result = contract.executePayment(USER1, 1, BIOMETRIC_HASH);
      expect(result.success).toBe(false);
      expect(result.error).toBe('ERR_NOT_AUTHORIZED');
    });

    it('should fail when payment is expired', () => {
      contract.advanceTime(150); // Advance past expiry
      const result = contract.executePayment(VALIDATOR, 1, BIOMETRIC_HASH);
      expect(result.success).toBe(false);
      expect(result.error).toBe('ERR_PAYMENT_EXPIRED');
    });

    it('should fail when payment already executed', () => {
      contract.executePayment(VALIDATOR, 1, BIOMETRIC_HASH);
      const result = contract.executePayment(VALIDATOR, 1, BIOMETRIC_HASH);
      expect(result.success).toBe(false);
      expect(result.error).toBe('ERR_PAYMENT_ALREADY_EXECUTED');
    });
  });

  describe('Payment Validation', () => {
    beforeEach(() => {
      contract.registerBiometricTemplate(USER1, BIOMETRIC_HASH);
      contract.createPaymentIntention(USER1, USER2, 2000, BIOMETRIC_HASH, 100, 'Test payment');
    });

    it('should return true for valid unexpired payment', () => {
      expect(contract.isPaymentValid(1)).toBe(true);
    });

    it('should return false for expired payment', () => {
      contract.advanceTime(150);
      expect(contract.isPaymentValid(1)).toBe(false);
    });

    it('should return false for executed payment', () => {
      contract.addValidator(OWNER, VALIDATOR);
      contract.executePayment(VALIDATOR, 1, BIOMETRIC_HASH);
      expect(contract.isPaymentValid(1)).toBe(false);
    });

    it('should return false for non-existent payment', () => {
      expect(contract.isPaymentValid(999)).toBe(false);
    });
  });

  describe('Time Management', () => {
    it('should advance time correctly', () => {
      expect(contract.getCurrentTime()).toBe(0);
      const result = contract.advanceTime(50);
      expect(result.success).toBe(true);
      expect(contract.getCurrentTime()).toBe(50);
    });

    it('should increment time on contract operations', () => {
      expect(contract.getCurrentTime()).toBe(0);
      contract.registerBiometricTemplate(USER1, BIOMETRIC_HASH);
      expect(contract.getCurrentTime()).toBe(1);
    });
  });
});